local K = require "zwei.kit"
local fd = K.finder
local B <const> = require "zwei.builtin.files.browse"
local path <const> = zwei.path

local ICON <const> = "symbol:folder"
local EDITORS <const> = { "vscode", "cursor", "zed", "sublime", "nova", "textmate", "idea", "phpstorm", "webstorm",
                          "pycharm", "goland", "rubymine", "xcode", "emacs" }
local TERMINALS <const> = { "iterm", "ghostty", "warp", "terminal" }

local function first(choice, list)
  if choice ~= "auto" then
    if not zwei.has("kit:" .. choice) then error(K.meta(choice).title .. " isn't available", 0) end
    return choice
  end
  for _, name in ipairs(list) do
    if zwei.has("kit:" .. name) then return name end
  end
end

local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then zwei.toast(tostring(err), { kind = "error", icon = ICON }) end
  end
end

local function selection()
  local s = fd.selection()
  if #s == 0 then error("Nothing selected in Finder", 0) end
  return s
end

local function edit(path)
  local name = first(zwei.opt.finder.editor, EDITORS)
  if name then return K.get(name).open(path) end
  zwei.edit(path)
end

local function term(dir)
  local name = first(zwei.opt.finder.terminal, TERMINALS)
  if not name then error("No terminal app found", 0) end
  K.get(name).open(dir)
end

local function choices(list)
  local out = { "auto" }
  for _, n in ipairs(list) do out[#out + 1] = n end
  return out
end

local function file_url(p)
  return "file://" .. p:gsub("[^/]+", zwei.url.encode)
end

local function copy_paths(paths)
  zwei.clip.set(table.concat(paths, "\n"))
  zwei.toast(#paths == 1 and ("Copied " .. path.short(paths[1])) or ("Copied " .. #paths .. " paths"), { icon = ICON })
end

local function copy_as(paths, format, label)
  local out = {}
  for i, p in ipairs(paths) do out[i] = format(p) end
  zwei.clip.set(table.concat(out, "\n"))
  zwei.toast("Copied " .. #out .. " " .. label .. (#out == 1 and "" or "s"), { icon = ICON })
end

local function edit_selection(paths)
  for _, p in ipairs(paths) do edit(p) end
end

local function selection_actions(paths)
  return {
    { title = "Copy Selected Paths", icon = "symbol:doc.on.doc", run = guard(function() copy_paths(paths) end) },
    { title = "Copy Selected Names", icon = "symbol:textformat", run = guard(function() copy_as(paths, path.base, "name") end) },
    { title = "Copy Selected File URLs", icon = "symbol:link", run = guard(function() copy_as(paths, file_url, "file URL") end) },
    { title = "Copy Selected Files", icon = "symbol:doc.on.clipboard", run = guard(function() zwei.clip.set { files = paths } end) },
    { title = "Open Selection in Editor", icon = "symbol:chevron.left.forwardslash.chevron.right", run = guard(function() edit_selection(paths) end) },
  }
end

local function context_items(read, make_items)
  local ok, value = pcall(function() return make_items(read()) end)
  if ok then return value end
  local msg = tostring(value):match("^[^\n]*")
  return { { title = msg, icon = "symbol:exclamationmark.triangle", disabled = msg } }
end

local function selection_view(title, make_items)
  zwei.push {
    title = title, icon = ICON,
    items = function() return context_items(fd.selection, function(paths)
      return #paths > 0 and make_items(paths) or {}
    end) end,
    empty = { icon = "cursorarrow.click", title = "Nothing Selected", subtitle = "Select files in Finder, then try again." },
  }
end

local function selected_items(paths)
  local entries, err = zwei.worker("zwei.builtin.files.scan", { paths = paths })
  if not entries then error(err, 0) end
  local items = {}
  for i, entry in ipairs(entries) do
    items[i] = B.item(entry.path, entry.dir)
    items[i].subtitle = path.short(entry.path)
  end
  return items
end

local function selection_options()
  selection_view("Finder Selection Actions", selection_actions)
end

local function new_file(dir)
  local name = zwei.ask("File name", { default = "untitled.txt", icon = ICON })
  if not name or name == "" then return end
  if name == "." or name == ".." or name:find("/", 1, true) then error("Enter a file name without folder components", 0) end
  local dest = path.join(dir or fd.dir(), name)
  if zwei.fs.exists(dest) then error(name .. " already exists", 0) end
  local ok, err = zwei.fs.write(dest, "")
  if not ok then error(err, 0) end
  fd.reveal(dest)
end

local function folder_actions(dir)
  return {
    { title = "Browse Folder", icon = "symbol:folder", run = function() return B.open(dir) end },
    { title = "Copy Folder Path", icon = "symbol:doc.on.doc", run = guard(function() copy_paths { dir } end) },
    { title = "Copy Folder File URL", icon = "symbol:link", run = guard(function() copy_as({ dir }, file_url, "file URL") end) },
    { title = "Reveal Folder in Finder", icon = "symbol:arrow.up.forward.app", run = guard(function() fd.reveal(dir) end) },
    { title = "Open Folder in Editor", icon = "symbol:chevron.left.forwardslash.chevron.right", run = guard(function() edit(dir) end) },
    { title = "Open Folder in Terminal", icon = "symbol:terminal", run = guard(function() term(dir) end) },
    { title = "New Text File Here", icon = "symbol:doc.badge.plus", run = guard(function() new_file(dir) end) },
  }
end

local function folder_options()
  zwei.push { title = "Finder Folder Actions", icon = ICON, items = function() return context_items(fd.dir, folder_actions) end }
end

return {
  name = "finder", title = "Finder", icon = ICON, order = 65, needs = "kit:finder",
  options = {
    { "editor", "auto", choices = choices(EDITORS), title = "Editor", group = "Open With" },
    { "terminal", "auto", choices = choices(TERMINALS), title = "Terminal", group = "Open With" },
  },
  commands = {
    { "Finder: Copy Selected Paths", icon = "symbol:doc.on.doc", keywords = { "path" },
      run = guard(function() copy_paths(selection()) end), drill = selection_options, drill_title = "Selection Actions" },
    { "Finder: Copy Front Folder Path", icon = "symbol:folder",
      run = guard(function() copy_paths { fd.dir() } end), drill = folder_options, drill_title = "Folder Actions" },
    { "Finder: Open Selection in Editor", icon = "symbol:chevron.left.forwardslash.chevron.right", keywords = { "code" },
      run = guard(function() edit_selection(selection()) end), drill = selection_options, drill_title = "Selection Actions" },
    { "Finder: Open Folder in Editor", icon = "symbol:chevron.left.forwardslash.chevron.right", keywords = { "code", "project" },
      run = guard(function() edit(fd.dir()) end), drill = folder_options, drill_title = "Folder Actions" },
    { "Finder: Open Folder in Terminal", icon = "symbol:terminal", keywords = { "shell", "cd" },
      run = guard(function() term(fd.dir()) end), drill = folder_options, drill_title = "Folder Actions" },
    { "Finder: Browse Front Folder", icon = ICON, keywords = { "files", "list" }, keep_open = true,
      run = guard(function() B.open(fd.dir()) end), drill = folder_options, drill_title = "Folder Actions" },
    { "Finder: Get Info", icon = "symbol:info.circle",
      run = guard(function() fd.info(selection()[1]) end), drill = selection_options, drill_title = "Selection Actions" },
    { "Finder: Selection in Launcher", icon = "symbol:checklist", keywords = { "selected" },
      run = function() selection_view("Finder Selection", selected_items) end, drill = selection_options, drill_title = "Selection Actions" },
    { "Finder: New Text File Here", icon = "symbol:doc.badge.plus", keywords = { "create", "touch" },
      run = guard(function() new_file() end), drill = folder_options, drill_title = "Folder Actions" },
  },
}
