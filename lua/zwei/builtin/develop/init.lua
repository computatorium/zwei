local N <const> = _zwei_native
local open_source <const> = require "zwei.builtin.develop.source"

local EDITORS <const> = {
  { "VS Code", app = "Visual Studio Code", id = "com.microsoft.VSCode", lua = true },
  { "Zed", app = "Zed", id = "dev.zed.Zed", lua = true },
  { "Cursor", app = "Cursor", id = "com.todesktop.230313mzl4w4u92", lua = true },
  { "Neovim", cli = "nvim", run = "nvim .", icon = "symbol:terminal", lua = true },
  { "TextMate", app = "TextMate", id = "com.macromates.TextMate" },
  { "Xcode", app = "Xcode", id = "com.apple.dt.Xcode" },
  { "Terminal", app = "Terminal", id = "com.apple.Terminal", kit = "terminal" },
  { "iTerm", app = "iTerm", id = "com.googlecode.iterm2", kit = "iterm" },
}

local NAMES <const> = { "Finder" }
for _, t in ipairs(EDITORS) do NAMES[#NAMES + 1] = t[1] end

local function agents() return require("zwei.builtin.agents") end

local function terminal_reason()
  local terminals = require("zwei.kit").util.TERMINALS
  local pick = zwei.opt.agents.terminal
  if pick ~= "auto" then
    local _, why = zwei.has("kit:" .. pick)
    return why
  end
  for _, name in ipairs(terminals) do
    if zwei.has("kit:" .. name) then return nil end
  end
  return "Needs a terminal app"
end

local function editor(name)
  return zwei.tbl.find(EDITORS, function(t) return t[1] == name end)
end

local function editor_reason(t)
  local req = t.kit and ("kit:" .. t.kit) or t.cli and ("cli:" .. t.cli) or ("app:" .. t.app)
  local ok, why = zwei.has(req)
  if not ok then return why end
  if t.run then return terminal_reason() end
end

local OPEN_ICON <const> = "symbol:arrow.up.forward.app"
local OPEN_TITLE <const> = "Choose Editor, Terminal or Agent"
local NEEDS_ZWEI <const> = "Needs the zwei command"

local M = {}

local function open(name, dir, project)
  dir = zwei.path.expand(dir)
  if name == "Finder" then return zwei.open(dir) end
  local t = editor(name)
  if not t then return agents().launch(name, dir) end
  local why = editor_reason(t)
  if why then zwei.toast(why, { kind = "warn" }) return false end
  if t.lua and (project or dir == zwei.paths.config or dir:find(zwei.paths.plugins .. "/", 1, true) == 1) then
    local b = agents().cli()
    if b then
      local r = zwei.proc.run { b, "editor", "setup", dir }
      if not r.ok then zwei.toast(zwei.str.trim(r.stderr), { kind = "warn" }) end
    end
  end
  if t.kit then return require("zwei.kit").util.term("", dir, t.kit) end
  if t.run then return agents().term(t.run, dir) end
  return zwei.open(dir, { with = zwei.headless and t.app or t.id })
end

---Open `dir` in an editor or tool by name ("Finder", "VS Code", …) or a harness id ("claude", …).
---@async
function M.open(name, dir) return open(name, dir) end

local function editor_menu(dir, prep, project)
  local function go(name) return function() if prep then prep() end open(name, dir, project) end end
  local out = { { "Finder", icon = "bundle:com.apple.finder", run = go("Finder") } }
  for _, t in ipairs(EDITORS) do
    local why = editor_reason(t)
    out[#out + 1] = { t[1], icon = t.icon or ("bundle:" .. t.id), disabled = why, run = not why and go(t[1]) or nil }
  end
  out[#out + 1] = { header = "Agents" }
  local why = terminal_reason()
  for _, a in ipairs(agents().menu(dir, prep)) do
    a.disabled = a.disabled or why
    if a.disabled then a.run = nil end
    out[#out + 1] = a
  end
  return out
end

---"Open in ▸" items for a folder: Finder, editors, then every agent harness.
---`prep` runs first inside the task, e.g. to create the folder.
---@param dir string
---@param prep fun()?
---@return zwei.Action[]
function M.menu(dir, prep) return editor_menu(dir, prep) end

local function default(dir, prep)
  return function()
    local name = zwei.opt.develop.open_with
    if prep then
      local t = editor(name)
      local why = t and editor_reason(t)
      if not why and not agents().cli() then why = NEEDS_ZWEI end
      if why then zwei.toast(why, { kind = "warn" }) return false end
      prep()
    end
    return open(name, dir, true)
  end
end

local function open_choices(title, dir, prep)
  local function menu()
    local out = editor_menu(dir, prep, true)
    if prep and not agents().cli() then
      for _, a in ipairs(out) do
        if a.run then a.disabled, a.run = NEEDS_ZWEI, nil end
      end
    end
    return out
  end
  local function drill()
    local out, kind = {}, "editor"
    for _, a in ipairs(menu()) do
      if a.header then
        kind = "agent"
      else
        local name = a[1]
        local t = editor(name)
        local keywords = { kind, t and (t.cli or t.app) or nil }
        if name == "Finder" then keywords = { "file manager" } end
        if t and t.kit then keywords = { "terminal", "shell" } end
        out[#out + 1] = { title = name, icon = a.icon, keywords = keywords, disabled = a.disabled, run = a.run }
      end
    end
    zwei.push { title = "Open " .. title .. " In", icon = OPEN_ICON,
                placeholder = "Find an editor, terminal or agent", items = out }
  end
  return { { "Open in", icon = OPEN_ICON, items = menu } }, drill
end

local function folder(title, dir, icon, prep)
  local actions, drill = open_choices(title, dir, prep)
  return { title = title, subtitle = zwei.path.short(dir), icon = icon or "symbol:folder", file = not prep and dir or nil,
           action = "Open in " .. zwei.opt.develop.open_with, run = default(dir, prep),
           actions = actions, drill = drill, drill_title = OPEN_TITLE }
end

local function packages()
  local out = { folder("Config", zwei.paths.config, "symbol:gearshape") }
  for _, p in ipairs(require("zwei.pkg").list()) do
    local spec = require("zwei.pkg").get(p.name).spec
    if spec.path then out[#out + 1] = folder(p.title, spec.path, p.icon) end
  end
  return out
end

local function package_sources()
  local titles = {}
  for _, p in ipairs(require("zwei.pkg").list()) do
    if p.path then titles[p.path] = p end
  end
  local out = {}
  for _, p in ipairs(N.pkg_list()) do
    local spec = titles[p.path] or p
    out[#out + 1] = { id = p.name, title = spec.title or p.name, subtitle = zwei.path.short(p.path),
                       icon = spec.icon or "symbol:doc.text", keywords = { p.name }, action = "Open in Zwei",
                       run = function() open_source(p.path) end }
  end
  return out
end

local function source()
  local b = agents().cli()
  if not b then error(NEEDS_ZWEI, 0) end
  local r = zwei.proc.run { b, "editor", "source", zwei.paths.data .. "/source" }
  if not r.ok then error(zwei.str.trim(r.stderr), 0) end
end

local function builtins()
  local out = {}
  for _, p in ipairs(require("zwei.pkg").list()) do
    if not p.plugin and p.name ~= "user" then
      local dir <const> = zwei.paths.data .. "/source/zwei/builtin/" .. p.name
      local item <const> = folder(p.title, dir, p.icon, source)
      if not zwei.headless then
        item.action = "View in Zwei"
        item.run = function()
          source()
          require("zwei.builtin.develop.source")(dir)
        end
      end
      out[#out + 1] = item
    end
  end
  return out
end

local function create()
  local name = zwei.ask("New package", { placeholder = "name, e.g. weather" })
  name = zwei.str.trim(name or "")
  if name == "" then return end
  local editor_name = zwei.opt.develop.open_with
  local choice = zwei.pick({
    { title = "Zwei", icon = "symbol:doc.text" },
    { title = editor_name, icon = OPEN_ICON },
  }, { title = "Open New Package In", placeholder = "Choose an editor" })
  if not choice then return end

  -- The CLI reloads before returning. Get the path from Core first.
  local request = N.json_encode { method = "pkg.new", args = { name = name } }
  local reply, err = zwei.proc.sh({ "/usr/bin/nc", "-U", zwei.paths.socket }, { stdin = request .. "\n", timeout = 8 })
  local result = reply and N.json_decode(reply)
  if not result or not result.ok then
    zwei.toast((result and result.error) or err or "Could not create package", { kind = "error" })
    return
  end
  local dir = result.result.path
  if choice.title == "Zwei" then open_source(dir) else M.open(editor_name, dir) end
  zwei.reload()
end

local examples <const> = require "zwei.examples.packages"
local config_actions, config_drill = open_choices("Config", zwei.paths.config)

M.spec = {
  name = "develop", title = "Develop", icon = "symbol:hammer", order = 90,
  summary = "Open config, packages and builtin source in editors and agents; scaffold packages",
  options = {
    { "open_with", "Finder", type = "enum", choices = NAMES, title = "Open Folders With" },
  },
  commands = {
    { "Open Config Folder", icon = "symbol:folder.badge.gearshape", keywords = { "develop", "editor" },
      run = default(zwei.paths.config), actions = config_actions,
      drill = config_drill, drill_title = OPEN_TITLE },
    { "Open init.lua", icon = "symbol:doc.text", keywords = { "config", "edit" }, run = function() zwei.edit(zwei.paths.init) end },
    { "Open Package Folder", icon = "symbol:shippingbox", keywords = { "develop", "plugin" },
      view = function() return { title = "Package Folders", placeholder = "Search packages", items = packages } end },
    { "Open Package in Zwei", icon = "symbol:doc.text", keywords = { "develop", "plugin", "edit", "source" }, needs = "host",
      view = function() return { title = "Open Package in Zwei", placeholder = "Search installed packages", items = package_sources } end },
    { "View Builtin Source", icon = "symbol:chevron.left.forwardslash.chevron.right", keywords = { "develop", "example" },
      view = function() return { title = "Builtin Source", placeholder = "Search builtin packages", items = builtins } end },
    { "Browse Package Examples", icon = examples.icon, keywords = { "develop", "plugin templates", "scaffold" }, run = examples.browse },
    { "New Package…", icon = "symbol:plus.square.dashed", keywords = { "develop", "plugin", "scaffold", "create" },
      needs = "host", run = create, drill = examples.browse, drill_title = "Browse Package Examples" },
  },
}

return setmetatable(M.spec, { __index = M })
