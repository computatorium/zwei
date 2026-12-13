local F <const> = zwei.files
local fs, path = zwei.fs, zwei.path
local WORKER <const> = "zwei.builtin.files.scan"
local Scan <const> = require(WORKER)

local M = { sort = "name" }
local MEM <const> = { mem = true }
local stack = {}
local menu

local short <const> = path.short

local watched = setmetatable({}, { __mode = "v" })
local generation = 0

function M.invalidate(paths)
  for _, p in ipairs(paths) do
    watched[path.dir(p)], watched[p] = nil, nil
  end
end

---A filtered page with size and date. Small folders are cached whole, so any filter or sort reuses one scan.
function M.list(dir, hidden, text, limit, offset, full)
  if hidden == nil then hidden = zwei.opt.files.browse_hidden or text:sub(1, 1) == "." end
  local sort = text == "" and M.sort or "name"
  local folders = zwei.opt.files.folders_first
  local page = table.concat({ sort, tostring(folders), limit, text, offset or "", full or "" }, "\0")
  local function load()
    local stamp, problem = fs.stamp(dir)
    if not stamp then return nil, problem end
    if not watched[dir] then
      generation = generation + 1
      watched[dir] = { generation }
    end
    local token = watched[dir]
    local key = table.concat({ "files", dir, tostring(hidden), stamp, token[1] }, "\0")
    local function scan()
      local r, err = zwei.worker(WORKER, { dir = dir, hidden = hidden, text = text, sort = sort,
                                           folders_first = folders, limit = limit, small = 512, offset = offset, full = full })
      if not r or r.error then return nil, r and r.error or err end
      if r.stamp ~= stamp or token ~= watched[dir] then return nil, "changed" end
      r.page, r.token = page, token
      return r
    end
    local entry, err = zwei.store.cache(key, 3, scan, MEM)
    if entry and not entry.small and entry.page ~= page then
      if text ~= "" then return scan() end
      return zwei.store.cache(key .. "\0" .. page, 3, scan, MEM)
    end
    return entry, err
  end
  local entry, err = load()
  if err == "cancelled" or err == "changed" then entry, err = load() end
  if not entry or not entry.entries then return {}, err end
  if entry.small then
    local entries, first, more = Scan.sorted(entry.entries, text, sort, limit, false, offset, full, folders)
    return entries, nil, first, more
  end
  return entry.entries, nil, entry.offset, entry.more
end

-- MARK: recent folders and locations

local function store() return zwei.store("files") end

function M.remember(dir)
  local s = store()
  if zwei.opt.files.recent == 0 then return end
  local list = { dir }
  for _, d in ipairs(s.recent or {}) do
    if d ~= dir and #list < 30 then list[#list + 1] = d end
  end
  s.recent = list
end

local function favorite(dir)
  local saved
  for _, d in ipairs(zwei.opt.files.locations) do
    if Scan.absolute(d) == dir then saved = d break end
  end
  return { saved and "Remove from Favorite Folders" or "Add to Favorite Folders",
           icon = saved and "symbol:star.slash" or "symbol:star", run = function()
    zwei.option.toggle("files.locations", saved or short(dir), not saved)
    zwei.refresh()
    return false
  end }
end

-- MARK: navigation

local function crumbs(dir)
  local parts = {}
  for part in short(dir):gmatch("[^/]+") do parts[#parts + 1] = part end
  if dir == "/" then return "Macintosh HD" end
  if #parts > 3 then parts = { "…", parts[#parts - 1], parts[#parts] } end
  local s = table.concat(parts, " › ")
  return short(dir):sub(1, 1) == "/" and ("/ › " .. s) or s
end

local open

local function parent(dir) return path.dir(dir) end

local function up(dir)
  local p = parent(dir)
  if #stack >= 2 and stack[#stack - 1] == p then
    zwei.pop()
  else
    open(p)
  end
  return false
end

local function sorts()
  local out = {}
  for _, s in ipairs { { "name", "Name" }, { "date", "Date Modified" }, { "size", "Size" } } do
    out[#out + 1] = { s[2], checked = M.sort == s[1], icon = "symbol:arrow.up.arrow.down", keep_open = true, run = function()
      M.sort = s[1]
      store().sort = s[1]
      zwei.refresh()
      return false
    end }
  end
  return out
end

function M.collect(paths)
  local files, seen = F.buffer(), {}
  for _, p in ipairs(files) do seen[p] = true end
  for _, p in ipairs(paths) do
    if not seen[p] then files[#files + 1], seen[p] = p, true end
  end
  zwei.toast(zwei.str.plural(#files, "file") .. " in Buffer", { icon = "symbol:tray.full" })
end

local function adjust(p, delta)
  local files = F.buffer()
  for i, f in ipairs(files) do
    if f == p then
      if delta == 0 then table.remove(files, i)
      elseif files[i + delta] then files[i], files[i + delta] = files[i + delta], f end
      break
    end
  end
  zwei.refresh()
  return false
end

local function buffer_items()
  local files = zwei.tbl.copy(F.buffer())
  if #files == 0 then return {} end
  local items = require("zwei.drag").actions { files = files, buffer = true }
  for _, it in ipairs(items) do it.section = "Actions" end
  items[#items + 1] = { title = "Clear Buffer", section = "Actions", icon = "symbol:xmark.circle", run = function()
    F.buffer_clear()
    zwei.refresh()
    return false
  end }
  local entries, err = zwei.worker(WORKER, { paths = files })
  if not entries then error(err, 0) end
  for i, e in ipairs(entries) do
    local p = e.path
    local it = M.item(p, e.dir)
    it.section, it.subtitle = "Buffer", i .. " · " .. short(path.dir(p))
    local actions = it.actions
    it.actions = function()
      local list = { { "Remove from Buffer", key = "alt+delete", icon = "symbol:tray.and.arrow.up", run = function() return adjust(p, 0) end } }
      if i > 1 then list[#list + 1] = { "Move Earlier", icon = "symbol:arrow.up", run = function() return adjust(p, -1) end } end
      if i < #files then list[#list + 1] = { "Move Later", icon = "symbol:arrow.down", run = function() return adjust(p, 1) end } end
      list[#list + 1] = "-"
      for _, a in ipairs(actions()) do list[#list + 1] = a end
      return list
    end
    items[#items + 1] = it
  end
  return items
end

local function buffer()
  zwei.push { title = "File Buffer", icon = "symbol:tray.full", placeholder = "Search actions and collected files",
              items = buffer_items, empty = { icon = "tray", title = "Empty Buffer", subtitle = "Press ⌥↑ on a file to add it." } }
  return false
end
M.buffer = buffer

local function toggle_hidden()
  zwei.option.set("files.browse_hidden", not zwei.opt.files.browse_hidden)
  zwei.refresh()
  return false
end

local function hidden_action()
  return { zwei.opt.files.browse_hidden and "Hide Hidden Files" or "Show Hidden Files",
           key = "cmd+shift+.", icon = "symbol:eye", run = toggle_hidden }
end

---Navigation and buffer actions for an entry; `ctx.dir` is the folder being shown, `ctx.text` the filter.
function M.nav(p, isdir, ctx)
  ctx = ctx or {}
  local here = ctx.dir or path.dir(p)
  local goup = ctx.up or function() return open(here == "" and "/" or here) end
  local into = ctx.into and function() return ctx.into(p) end or function() open(p) return false end
  local out, go = {}, {}
  if isdir then
    out[#out + 1] = { "Open in Zwei", key = "tab", icon = "symbol:arrow.right", run = into }
    out[#out + 1] = favorite(p)
  end
  if ctx.dir then out[#out + 1] = hidden_action() end
  if #(store().recent or {}) > 0 then
    go[#go + 1] = { "Clear Recent Folders", icon = "symbol:clock.arrow.circlepath", run = function()
      store().recent = {}
      zwei.refresh()
      return false
    end }
  end
  out[#out + 1] = { "Enclosing Folder", key = "cmd+up", icon = "symbol:arrow.up", run = goup }
  if ctx.dir and ctx.text == "" then go[#go + 1] = { "Enclosing Folder", key = "left", icon = "symbol:arrow.left", run = goup } end
  go[#go + 1] = { "Recent Folders and Locations", key = "cmd+shift+o", icon = "symbol:clock", run = function() return M.locations_view() end }
  out[#out + 1] = { "Navigate", icon = "symbol:arrow.left.arrow.right", items = go }
  out[#out + 1] = { "Sort By", icon = "symbol:arrow.up.arrow.down", items = sorts }
  local function add()
    zwei.toast(path.base(p) .. " added · " .. F.buffer_add(p) .. " in Buffer", { icon = "symbol:tray.and.arrow.down" })
    return false
  end
  out[#out + 1] = { "Buffer", icon = "symbol:tray", items = {
    { "Add to Buffer", key = "alt+up", icon = "symbol:tray.and.arrow.down", keep_open = true, run = add },
    { "Add to Buffer", key = "alt+down", icon = "symbol:tray.and.arrow.down", keep_open = true, run = add },
    { "Remove Last", key = "alt+left", icon = "symbol:tray.and.arrow.up", keep_open = true, run = function()
      zwei.toast(F.buffer_pop() .. " in Buffer")
      zwei.refresh()
      return false
    end },
    { "Act on Buffer…", key = "alt+right", icon = "symbol:tray.full", run = buffer },
    { "Clear Buffer", icon = "symbol:xmark.circle", keep_open = true, run = function() F.buffer_clear() zwei.refresh() zwei.toast("Buffer cleared") return false end },
  } }
  return out
end

---A launcher item for a file or folder, with navigation, buffer and file actions.
function M.item(p, isdir, ctx)
  menu = menu or require("zwei.builtin.files.actions").menu
  local e = ctx and ctx.entry
  local size = e and e.size
  local detail = isdir and "Folder" or size and size >= 0 and zwei.str.bytes(size) or nil
  local sub = short(path.dir(p))
  if e then
    local date = e.mtime and e.mtime > 0 and zwei.time.ago(e.mtime) or nil
    sub = detail and date and (detail .. " · " .. date) or detail or date or ""
  end
  local drill = isdir and function() return open(p) end or nil
  return {
    title = path.base(p), subtitle = sub, icon = (isdir and "folder:" or "file:") .. p, file = p, id = p,
    drill = drill, drill_title = drill and "Open Folder" or nil,
    run = function()
      if drill and zwei.opt.files.enter_folder and not F.types(p, true).bundle then return drill() end
      zwei.open(p)
    end,
    actions = function()
      local list = {}
      for _, a in ipairs(menu(p, isdir)) do list[#list + 1] = a end
      list[#list + 1] = "-"
      for _, a in ipairs(M.nav(p, isdir, ctx)) do list[#list + 1] = a end
      return list
    end,
    preview = function() return zwei.preview.file(p) end,
  }
end

---Push a folder view: filter by typing, Tab/→ to go in, ←/⌘↑ to go up.
function open(dir)
  dir = dir:gsub("/+$", "")
  if dir == "" then dir = "/" end
  M.remember(dir)
  stack[#stack + 1] = dir
  local function goup() return up(dir) end
  local back = { { "Enclosing Folder", key = "cmd+up", run = goup }, { "Enclosing Folder", key = "left", run = goup } }
  local offset, last_sort, last_cap = 0
  zwei.push {
    title = crumbs(dir), icon = "folder:" .. dir, placeholder = "Filter " .. (dir == "/" and "Macintosh HD" or path.base(dir)),
    empty = { title = "Loading Folder…", icon = "folder" },
    query = function(t, ctx)
      local text = t or ""
      local cap = math.min(400, math.floor(zwei.opt.launcher.max_results))
      if text ~= "" or last_sort ~= M.sort or last_cap ~= cap then offset = 0 end
      last_sort, last_cap = M.sort, cap
      local size = cap - 2
      local entries, err, first, more
      if text == "" then
        entries, err, first, more = M.list(dir, nil, text, size, offset, cap)
      else
        entries, err = M.list(dir, nil, text, 400)
      end
      local out = {}
      for _, e in ipairs(entries) do
        out[#out + 1] = M.item(e.path, e.dir, { dir = dir, entry = e, up = goup, text = text })
      end
      if first then
        offset = first
        local function move(to)
          return function()
            offset = to
            zwei.refresh(ctx.source)
            return false
          end
        end
        if first > 0 then
          out[#out + 1] = { title = "Previous Page", icon = "symbol:chevron.up", actions = back, run = move(first - size) }
        end
        if more then
          out[#out + 1] = { title = "Next Page", icon = "symbol:chevron.down", actions = back, run = move(first + size) }
        end
      end
      if #out == 0 then
        local title = err and "Could Not Open Folder" or text == "" and "Empty Folder" or "No Matches"
        out[1] = { title = title, subtitle = err and err:match("[^\r\n]+") or short(dir), icon = "symbol:folder",
                   actions = { back[1], back[2], hidden_action(), favorite(dir) },
                   run = function() return false end }
      end
      return out
    end,
    close = function()
      for i = #stack, 1, -1 do
        if stack[i] == dir then table.remove(stack, i) break end
      end
    end,
  }
  return false
end
M.open = open

---Root view: recent folders, favourites and volumes.
local function location_items()
  local o = zwei.opt.files
  local entries, err = zwei.worker(WORKER, { recent = store().recent or {}, limit = math.floor(o.recent),
                                            locations = o.locations, volumes = o.volumes })
  if not entries then error(err, 0) end
  local items = {}
  for _, entry in ipairs(entries) do
    local d = entry.path
    local it = M.item(d, true)
    if d == "/" then it.title = "Macintosh HD" end
    it.section, it.subtitle = entry.section, short(d)
    it.run = function() return open(d) end
    items[#items + 1] = it
  end
  if #F.buffer() > 0 then
    items[#items + 1] = { title = "Buffer", subtitle = zwei.str.plural(#F.buffer(), "file"), icon = "symbol:tray.full", section = "Locations", run = buffer }
  end
  return items
end

function M.locations_view()
  zwei.push { title = "Folders", icon = "symbol:folder", placeholder = "Recent folders and locations", items = location_items,
              empty = { icon = "folder", title = "No Locations", subtitle = "Add favorite folders in Files settings." } }
  return false
end

M.parent = parent

function M.setup()
  M.sort = store().sort or "name"
end

return M
