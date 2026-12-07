local F <const> = zwei.files
local fs, path = zwei.fs, zwei.path
local N <const> = _zwei_native
local WORKER <const> = "zwei.builtin.files.scan"
local Scan <const> = require(WORKER)

local M = { sort = "name" }
local cache, order, pending = {}, {}, {}
local cancelled_key, cancelled_at
local stack = {}
local menu

local function home() return path.expand("~") end

local function short(p)
  local h = home()
  if p == h then return "~" end
  if p:sub(1, #h + 1) == h .. "/" then return "~" .. p:sub(#h + 1) end
  return p
end

local function remember(key, page, result)
  local folder = cache[key]
  if not folder then
    order[#order + 1] = key
    if #order > 8 then cache[table.remove(order, 1)] = nil end
  end
  if not folder or folder.stamp ~= result.stamp or result.small then
    folder = { stamp = result.stamp, pages = {} }
    cache[key] = folder
  end
  local pages = folder.pages
  for i, entry in ipairs(pages) do
    if entry.page == page then table.remove(pages, i) break end
  end
  result.at, result.page = N.now(), page
  table.insert(pages, 1, result)
  pages[4] = nil
end

---A filtered page with size and date. Cache whole listings only for small folders.
function M.list(dir, hidden, text, limit, offset, full)
  if hidden == nil then hidden = zwei.opt.files.hidden end
  local sort = text == "" and M.sort or "name"
  local key = dir .. "\0" .. tostring(hidden)
  local page = sort .. "\0" .. limit .. "\0" .. text
  if offset then page = page .. "\0" .. offset .. "\0" .. full end
  local function cached()
    local stamp = N.fs_dir_stamp(dir)
    local folder = cache[key]
    if folder and folder.stamp == stamp then
      local now = N.now()
      for i, entry in ipairs(folder.pages) do
        if now - entry.at < 3 and (entry.small or entry.page == page) then
          if i > 1 then table.insert(folder.pages, 1, table.remove(folder.pages, i)) end
          return entry, stamp
        end
      end
    end
    return nil, stamp
  end
  local entry, stamp = cached()
  if not entry and text ~= "" and cancelled_key == key and N.now() - cancelled_at < 0.1 then
    zwei.wait(0.012)
    entry, stamp = cached()
  end
  local err
  if not entry then
    local request = key .. "\0" .. (stamp or "") .. "\0" .. page
    entry, err = zwei._task.suspend(function(done)
      local job = pending[request]
      if job then
        job.waiters[done] = true
      else
        job = { waiters = { [done] = true } }
        pending[request] = job
        local function complete(result, problem)
          if pending[request] ~= job then return end
          pending[request] = nil
          if result and result.stamp then remember(key, page, result) end
          for notify in pairs(job.waiters) do notify(result, problem) end
        end
        local ok, handle = pcall(zwei.worker, WORKER, { dir = dir, hidden = hidden, text = text, sort = sort,
                                                       limit = limit, small = 512, offset = offset, full = full }, complete)
        if ok then job.handle = handle else complete(nil, tostring(handle)) end
      end
      return function()
        job.waiters[done] = nil
        if not next(job.waiters) and pending[request] == job then
          pending[request] = nil
          cancelled_key, cancelled_at = key, N.now()
          job.handle:cancel()
        end
      end
    end)
  end
  if not entry or not entry.entries then return {}, entry and entry.error or err end
  if entry.small then
    local entries, first, more = Scan.sorted(entry.entries, text, sort, limit, false, offset, full)
    return entries, nil, first, more
  end
  return entry.entries, nil, entry.offset, entry.more
end

local function when(t)
  if not t or t == 0 then return nil end
  local d = os.time() - t
  if d < 60 then return "Just now" end
  if d < 3600 then return math.floor(d / 60) .. " min ago" end
  if d < 86400 then return math.floor(d / 3600) .. " h ago" end
  local date = os.date(d < 86400 * 300 and "%b %d" or "%b %d, %Y", t)
  return (date:gsub(" 0(%d)", " %1"))
end

local function bytes(n)
  if not n or n < 0 then return nil end
  local u = { "bytes", "KB", "MB", "GB", "TB" }
  local i = 1
  while n >= 1000 and i < #u do n, i = n / 1000, i + 1 end
  return i == 1 and (n .. " bytes") or string.format(n < 10 and "%.1f %s" or "%.0f %s", n, u[i])
end

-- MARK: recent folders and locations

local function store() return zwei.store("files") end

function M.remember(dir)
  local s = store()
  local list = { dir }
  for _, d in ipairs(s.recent or {}) do
    if d ~= dir and #list < 30 then list[#list + 1] = d end
  end
  s.recent = list
end

function M.recent()
  local out = {}
  for _, d in ipairs(store().recent or {}) do
    if fs.exists(d) then out[#out + 1] = d end
  end
  return out
end

function M.locations()
  local h = home()
  local favs = { h, h .. "/Desktop", h .. "/Documents", h .. "/Downloads", "/Applications", h .. "/Projects", h .. "/Pictures",
                 h .. "/Movies", h .. "/Music", h .. "/Library/Mobile Documents/com~apple~CloudDocs", "/" }
  local out = {}
  for _, d in ipairs(favs) do
    if fs.exists(d) then out[#out + 1] = d end
  end
  for _, v in ipairs(fs.list("/Volumes")) do
    if v.name ~= "Macintosh HD" and v.dir then out[#out + 1] = v.path end
  end
  return out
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

local function parent(dir) return dir == "/" and "/" or (path.dir(dir) == "" and "/" or path.dir(dir)) end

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

local function buffer()
  local files = F.buffer()
  local items = {}
  if #files > 0 then
    for _, a in ipairs(require("zwei.drag").actions { files = files }) do items[#items + 1] = a end
  end
  items[#items + 1] = { title = "Clear Buffer", icon = "symbol:xmark.circle", run = function() F.buffer_clear() zwei.toast("Buffer cleared") end }
  zwei.push { title = #files .. " file" .. (#files == 1 and "" or "s") .. " in Buffer", icon = "symbol:tray.full",
              placeholder = "Act on " .. #files .. " files", items = items }
  return false
end
M.buffer = buffer

---Navigation and buffer actions for an entry; `ctx.dir` is the folder being shown, `ctx.text` the filter.
function M.nav(p, isdir, ctx)
  ctx = ctx or {}
  local here = ctx.dir or path.dir(p)
  local goup = ctx.up or function() return open(here == "" and "/" or here) end
  local into = ctx.into and function() return ctx.into(p) end or function() open(p) return false end
  local out, go = {}, {}
  if isdir then
    out[#out + 1] = { "Open in Zwei", key = "tab", icon = "symbol:arrow.right", run = into }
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
      return false
    end },
    { "Act on Buffer…", key = "alt+right", icon = "symbol:tray.full", run = buffer },
    { "Clear Buffer", icon = "symbol:xmark.circle", keep_open = true, run = function() F.buffer_clear() zwei.toast("Buffer cleared") return false end },
  } }
  return out
end

---A launcher item for a file or folder, with navigation, buffer and file actions.
function M.item(p, isdir, ctx)
  menu = menu or require("zwei.builtin.files.actions").menu
  local e = ctx and ctx.entry
  local detail = isdir and "Folder" or bytes(e and e.size)
  local sub = short(path.dir(p))
  if e then
    local date = when(e.mtime)
    sub = detail and date and (detail .. " · " .. date) or detail or date or ""
  end
  local drill = isdir and function() return open(p) end or nil
  return {
    title = path.base(p), subtitle = sub, icon = (isdir and "folder:" or "file:") .. p, file = p, id = p,
    drill = drill, drill_title = drill and "Open Folder" or nil,
    run = function() zwei.open(p) end,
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
                   actions = back,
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
function M.locations_view()
  local items = {}
  local function add(d, section)
    local it = M.item(d, true, { up = function() return false end })
    it.section, it.subtitle = section, short(d)
    it.run = function() open(d) return false end
    it.id = section .. d
    items[#items + 1] = it
  end
  for i, d in ipairs(M.recent()) do if i <= 8 then add(d, "Recent") end end
  for _, d in ipairs(M.locations()) do add(d, "Locations") end
  if #F.buffer() > 0 then
    items[#items + 1] = { title = "Buffer", subtitle = #F.buffer() .. " files", icon = "symbol:tray.full", section = "Locations", run = buffer }
  end
  zwei.push { title = "Folders", icon = "symbol:folder", placeholder = "Recent folders and locations", items = items }
  return false
end

M.short, M.parent = short, parent

function M.setup()
  M.sort = store().sort or "name"
end

return M
