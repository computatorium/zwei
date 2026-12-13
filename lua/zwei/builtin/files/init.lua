local fs, path = zwei.fs, zwei.path
local N <const> = _zwei_native

require "zwei.builtin.files.actions"
local B <const> = require "zwei.builtin.files.browse"
local SCAN <const> = "zwei.builtin.files.scan"
local Scan <const> = require(SCAN)
local F <const> = zwei.files
local rules_version = 0

local function opts()
  local o = zwei.opt.files
  local roots = {}
  for _, r in ipairs(o.roots) do roots[#roots + 1] = r end
  return { roots = roots, skip = o.skip, hidden = o.hidden, limit = o.index_limit, depth = o.depth }
end

local configured = false

local function configure()
  configured = true
  N.index_config(opts())
end

local function open_search(text)
  zwei.push { title = "Files", icon = "symbol:doc", placeholder = "Search by name, ext:pdf or kind:folder", text = text,
              source = "files", limit = zwei.opt.files.limit,
              empty = { icon = "doc", title = "No Files to Show", subtitle = "Search by file name." } }
end

local function escape(text)
  return (text:gsub([=[[\"*?]]=], function(c) return "\\" .. c end))
end

local function mdfind(argv, limit) return zwei.proc.run(argv, { timeout = 3, max_nul_records = limit }) end

local function filter(text)
  local key, value, rest = text:match("^%s*(%a+):([^%s]+)%s*(.*)$")
  if not key then return text end
  key, value = key:lower(), value:lower()
  if key == "kind" and value == "folder" then return rest, nil, true end
  local extensions = key == "kind" and F._extensions(value) or key == "ext" and value:gsub("^%.", ""):gsub(",%.", ",")
  if extensions and extensions:match("^[%w_,+-]+$") and #extensions <= 512 then return rest, extensions end
  return text
end

local function rules()
  local o, skip = opts(), {}
  for _, s in ipairs(o.skip) do skip[#skip + 1] = Scan.absolute(s) or s end
  return { roots = o.roots, skip = skip, hidden = o.hidden, depth = math.floor(math.max(1, math.min(64, o.depth))) }
end

local function cold(text, limit, version, extensions, folders)
  text = zwei.str.trim(text)
  if text:find("%c") then return {} end
  local folder, needle = text:match("^(.*)/([^/]*)$")
  needle = zwei.str.trim(needle or text)
  if needle == "" and not extensions then return {} end

  local absolute, scope
  if folder and (folder == "" or folder == "~" or folder:sub(1, 1) == "/" or folder:sub(1, 2) == "~/") then
    absolute = Scan.absolute(folder == "" and "/" or folder)
    if not absolute then return {} end
  elseif folder then
    local relative = Scan.absolute("/" .. folder)
    if not relative then return {} end
    if relative ~= "/" then scope = zwei.str.case(relative, "lower") .. "/" end
  end
  local request = rules()
  if #request.roots == 0 then return {} end
  request.within, request.scope = absolute, scope
  local locations = zwei.worker(SCAN, request)
  if version ~= rules_version or not locations or #locations.dirs == 0 then return {} end
  local argv = { "mdfind", "-0" }
  for _, dir in ipairs(locations.dirs) do
    argv[#argv + 1], argv[#argv + 2] = "-onlyin", dir
  end

  local words, terms = {}, {}
  local spaced = needle:gsub("\226\128[\144-\149]", " "):gsub("\194\160", " ")
  for word in spaced:gmatch("[^%s_-]+") do
    words[#words + 1], terms[#terms + 1] = word, escape(word)
  end
  local pattern = #words > 1 and table.concat(terms, "*") or escape(needle)
  argv[#argv + 1] = ('kMDItemFSName == "*%s*"cd'):format(pattern)

  request.folders = folders
  if extensions then
    local conditions = {}
    request.extensions = {}
    for e in extensions:gmatch("[^,]+") do
      conditions[#conditions + 1] = ('kMDItemFSName == "*.%s"cd'):format(e)
      request.extensions[e] = true
    end
    if #conditions == 0 then return {} end
    local clause = "(" .. table.concat(conditions, " || ") .. ")"
    argv[#argv] = needle == "" and clause or argv[#argv] .. " && " .. clause
  elseif folders then
    argv[#argv] = argv[#argv] .. ' && kMDItemContentTypeTree == "public.folder"'
  end
  local res = mdfind(argv, math.min(500, math.max(80, limit * 4)))
  if version ~= rules_version then return {} end
  local paths = {}
  for p in res.stdout:gmatch("[^%z]+") do paths[#paths + 1] = p end
  if #paths == 0 then return {} end
  request.roots, request.paths, request.limit = locations.roots, paths, limit
  request.text = #words > 1 and table.concat(words, " ") or needle
  return zwei.worker(SCAN, request) or {}
end

-- A headless engine exits too soon to profit from an index, so it always searches cold.
local function indexed(text, limit, ctx, deliver)
  local version = rules_version
  local name, extensions, folders = filter(text)
  local function fallback()
    local entries = cold(name, limit, version, extensions, folders)
    if version == rules_version then deliver(entries) end
  end
  if zwei.headless then return fallback() end
  if not configured then configure() end
  if N.index_status().entries == 0 then
    zwei.wait(0.045)
    if version ~= rules_version then return end
    if N.index_status().entries == 0 then return fallback() end
  end
  local query = extensions and ("ext:" .. extensions .. " " .. name) or name
  N.index_find(query, limit, folders or false, function(entries)
    if version == rules_version then deliver(entries) end
  end, ctx._client)
end

local function file(hit)
  if type(hit) == "table" then return B.item(hit.path, hit.dir) end
  return B.item(hit)
end

local function search(text, ctx)
  if text == "" then return {} end
  indexed(text, zwei.opt.files.limit, ctx, function(paths)
    local out = {}
    for i, hit in ipairs(paths) do out[i] = file(hit) end
    ctx.set(out)
  end)
end

local function root(text, ctx)
  if not zwei.opt.files.root then return {} end
  local cap = math.floor(zwei.opt.files.root_limit)
  indexed(text, cap + 1, ctx, function(paths)
    local out = {}
    local function more() open_search(text) end
    for i = 1, math.min(cap, #paths) do
      local it = file(paths[i])
      it.section = "Files"
      if #paths > cap then
        local actions = it.actions
        it.actions = function()
          local list = actions()
          list[#list + 1] = "-"
          list[#list + 1] = { "Search More Files", key = "cmd+shift+enter", icon = "symbol:magnifyingglass", run = more }
          return list
        end
      end
      out[i] = it
    end
    if #paths > cap then
      out[#out + 1] = { title = "Search More Files", section = "Files", icon = "symbol:magnifyingglass",
                        action = "Search", id = "files.more", run = more }
    end
    ctx.set(out)
  end)
end

local function spotlight(text, roots, limit)
  local argv = { "/usr/bin/mdfind", "-0" }
  for _, root in ipairs(roots) do
    local dir = path.expand(root)
    if dir:sub(1, 1) == "/" then argv[#argv + 1], argv[#argv + 2] = "-onlyin", dir end
  end
  if #argv == 2 then return { stdout = "" } end
  argv[#argv + 1] = ('kMDItemTextContent == "*%s*"cd'):format(escape(text))
  return mdfind(argv, limit)
end

local function search_contents()
  zwei.push {
    title = "File Contents", debounce = 0.22, icon = "symbol:doc.text.magnifyingglass", placeholder = "Search Spotlight file contents",
    empty = { icon = "doc.text.magnifyingglass", title = "No Files to Show", subtitle = "Enter at least three characters." },
    query = function(text)
      text = zwei.str.trim(text)
      local request, version = rules(), rules_version
      if (utf8.len(text) or 0) < 3 or #request.roots == 0 or text:find("%c") then return {} end
      local locations = zwei.worker(SCAN, request)
      if version ~= rules_version or not locations or #locations.dirs == 0 then return {} end
      request.roots, request.paths, request.limit = locations.roots, {}, zwei.opt.files.limit
      local res = spotlight(text, locations.dirs, math.min(500, request.limit * 4))
      if version ~= rules_version then return {} end
      if not res.ok and res.stdout == "" then
        return { { title = "Spotlight didn't answer", subtitle = "Try again in a moment.", icon = "symbol:exclamationmark.triangle",
                   disabled = "Spotlight didn't answer" } }
      end
      for p in res.stdout:gmatch("[^%z]+") do request.paths[#request.paths + 1] = p end
      local entries = zwei.worker(SCAN, request)
      if version ~= rules_version then return {} end
      local out = zwei.tbl.map(entries or {}, file)
      if #out == 0 then
        out[1] = { title = "No Matching Files", subtitle = "Spotlight searches indexed file contents.",
                   icon = "symbol:doc.text.magnifyingglass", run = function() return false end }
      end
      return out
    end,
  }
  return false
end

local function browse(text)
  if text == "~" then text = "~/" end
  if not (text:sub(1, 1) == "/" or text:sub(1, 2) == "~/") then return {} end
  local full = path.expand(text)
  local dir, partial = full:match("^(.*/)([^/]*)$")
  if not dir then return {} end
  local folder = dir == "/" and "/" or dir:gsub("/$", "")
  local entries = B.list(folder, nil, partial, 120)
  local ctx = { dir = folder, text = partial,
                into = function(p) zwei.query(path.short(p) .. "/") return false end,
                up = function()
                  local up = B.parent(folder)
                  zwei.query(up == "/" and "/" or (path.short(up) .. "/"))
                  return false
                end }
  local out = {}
  for _, e in ipairs(entries) do
    out[#out + 1] = B.item(e.path, e.dir, setmetatable({ entry = e }, { __index = ctx }))
  end
  return out
end

local dirty, watchers = false, {}

local function watch()
  for _, w in ipairs(watchers) do w:stop() end
  watchers = {}
  local o = opts()
  for _, r in ipairs(o.roots) do
    watchers[#watchers + 1] = fs.watch(r, function(paths)
      B.invalidate(paths)
      if N.index_touch(paths) then dirty = true end
    end, { recursive = true, names = true, hidden = o.hidden, skip = o.skip })
  end
end

return {
  name = "files", title = "Files", icon = "symbol:doc", order = 12,
  options = {
    { "root", true, title = "Show Files in Main Search", group = "Search" },
    { "limit", 60, min = 5, max = 300, title = "Results", group = "Search" },
    { "root_limit", 4, min = 1, max = 30, title = "Files in Main Search", tab = "Search", group = "Results" },
    { "locations", { "~", "~/Desktop", "~/Documents", "~/Downloads", "/Applications", "~/Projects", "~/Pictures",
                     "~/Movies", "~/Music", "~/Library/Mobile Documents/com~apple~CloudDocs", "/" },
      type = "list", title = "Favorite Folders", tab = "Browse", group = "Locations" },
    { "volumes", true, title = "Show Mounted Volumes", tab = "Browse", group = "Locations" },
    { "recent", 8, min = 0, max = 30, title = "Recent Folders", tab = "Browse", group = "Locations" },
    { "folders_first", false, title = "Keep Folders on Top", tab = "Browse", group = "Navigation" },
    { "browse_hidden", false, title = "Show Hidden Files While Browsing", tab = "Browse", group = "Navigation" },
    { "enter_folder", false, title = "Return Opens Folders in Zwei", tab = "Browse", group = "Navigation" },
    { "roots", { "/" }, title = "Indexed Locations", group = "Index" },
    { "skip", { "System", "private", "dev", "cores", "usr", "bin", "sbin", "opt", "Volumes", "Library", "node_modules",
                "target", ".git", "DerivedData", "Pods", "__pycache__", "venv", ".venv", "site-packages", "Caches", ".Trash" },
      title = "Skipped Folders", group = "Index" },
    { "hidden", false, title = "Include Hidden Files", group = "Index" },
    { "index_limit", 1500000, min = 10000, max = 5000000, step = 10000, title = "Maximum Files", group = "Index" },
    { "depth", 24, min = 1, max = 64, title = "Maximum Folder Depth", group = "Index" },
    { "preview.highlight", true, title = "Syntax Highlighting", group = "Previews" },
    { "preview.archives", true, title = "Archive Contents", group = "Previews" },
    { "preview.font", "", type = "font", title = "Code Font", group = "Previews" },
    { "terminal", "Terminal", type = "app", group = "Actions", hidden = true },
  },
  sources = {
    { name = "files", title = "Files", icon = "symbol:doc", prefix = "'", root = true, min_query = 1, query = search, frecency = false },
    { name = "files.root", title = "Files", icon = "symbol:doc", root = true, min_query = 3, query = root, weight = 0.7, frecency = false },
    { name = "browse", title = "Browse", icon = "symbol:folder", root = true, min_query = 1, query = browse, weight = 2 },
  },
  commands = {
    { "Search Files", icon = "symbol:magnifyingglass", keywords = { "find", "spotlight" },
      action = "Search", run = function() open_search() end },
    { "Search File Contents", icon = "symbol:doc.text.magnifyingglass", keywords = { "spotlight", "document text" }, run = search_contents },
    { "Rebuild File Index", icon = "symbol:arrow.triangle.2.circlepath", keywords = { "files" },
      state = function()
        local s = N.index_status()
        return s.scanning and "Indexing…" or zwei.str.plural(s.entries, "file")
      end,
      run = function()
        if configured then N.index_rebuild() else configure() end
        zwei.toast("Rebuilding file index")
      end },
    { "Browse Folders", icon = "symbol:folder", keywords = { "recent folders", "locations", "finder", "favorites" },
      run = function() return B.locations_view() end },
    { "File Buffer", icon = "symbol:tray.full", keywords = { "files", "selection" }, when = function() return #F.buffer() > 0 end,
      state = function() return zwei.str.plural(#F.buffer(), "file") end, run = function() return B.buffer() end },
    { "Undo Move to Trash", icon = "symbol:arrow.uturn.backward", keywords = { "put back", "restore", "files" },
      when = F.can_untrash, run = function()
        local n, err = F.untrash()
        local result = n > 0 and ("Put back " .. zwei.str.plural(n, "item")) or nil
        zwei.toast(err and (result and (result .. ". " .. err) or err) or result or "Nothing to put back")
      end },
  },
  actions = {
    { "Reveal in Finder", accepts = { "files" }, icon = "symbol:folder", run = function(p) zwei.open(p.files[1], { reveal = true }) end },
    { "Copy Paths", accepts = { "files" }, icon = "symbol:doc.on.doc",
      run = function(p) zwei.clip.copy(table.concat(p.files, "\n"), { toast = zwei.str.plural(#p.files, "path") }) end },
    { "Copy Files", accepts = { "files" }, icon = "symbol:doc.on.clipboard", run = function(p)
      zwei.clip.copy({ files = p.files }, { toast = zwei.str.plural(#p.files, "file") })
    end },
    { "Copy Names", accepts = { "files" }, icon = "symbol:textformat", run = function(p)
      zwei.clip.copy(table.concat(zwei.tbl.map(p.files, path.base), "\n"), { toast = zwei.str.plural(#p.files, "name") })
    end },
    { "Copy Markdown Links", accepts = { "files" }, icon = "symbol:link", run = function(p)
      local links = zwei.tbl.map(p.files, function(f) return zwei.str.mdlink(path.base(f), zwei.url.file(f)) end)
      zwei.clip.copy(table.concat(links, "\n"), { toast = zwei.str.plural(#links, "link") })
    end },
    { "Share Files…", accepts = { "files" }, needs = "host", icon = "symbol:square.and.arrow.up",
      run = function(p) N.host("files.share", { paths = p.files }) end },
    { "Add to File Buffer", accepts = { "files" }, icon = "symbol:tray.and.arrow.down",
      when = function(p) return not p.buffer end, run = function(p) B.collect(p.files) end },
    { "Move to Trash", accepts = { "files" }, icon = "symbol:trash", run = function(p)
      if #p.files > 1 and not zwei.confirm("Move " .. #p.files .. " items to the Trash?", { ok = "Move to Trash", danger = true }) then return false end
      local n = F.trash(p.files)
      zwei.toast("Moved " .. zwei.str.plural(n, "item") .. " to Trash")
    end },
    { "Compress", accepts = { "files" }, icon = "symbol:doc.zipper", when = function(p)
      local dir = path.dir(p.files[1])
      for _, f in ipairs(p.files) do if path.dir(f) ~= dir then return false end end
      return true
    end, run = function(p)
      local out = F.compress(p.files, "zip")
      if out then zwei.toast("Created " .. path.base(out), { icon = "file:" .. out }) end
    end },
    { "Extract", accepts = { "files" }, icon = "symbol:arrow.up.bin",
      when = function(p)
        for _, f in ipairs(p.files) do if not F.types(f, false).archive then return false end end
        return true
      end, run = function(p)
        for _, f in ipairs(p.files) do
          local dest = F.extract(f)
          if dest then zwei.toast("Extracted " .. path.base(dest), { icon = "file:" .. dest }) end
        end
      end },
    { "Combine into PDF", accepts = { "files" }, icon = "symbol:doc.on.doc", needs = "host",
      when = function(p)
        if #p.files < 2 then return false end
        for _, f in ipairs(p.files) do
          local t = F.types(f, false)
          if not (t.pdf or t.image) then return false end
        end
        return true
      end, run = function(p)
        local r, err = F.native("files.pdf", { op = "combine", paths = p.files })
        if not r then error(err, 0) end
        zwei.toast("Created " .. path.base(r.path), { icon = "file:" .. r.path })
      end },
  },
  setup = function()
    B.setup()
    if not zwei.headless then
      configure()
      watch()
    end
    zwei.timer.every(600, function()
      if dirty then
        dirty = false
        N.index_rebuild()
      end
    end)
    zwei.option.watch("files", function(_, key)
      if key == "files.roots" or key == "files.skip" or key == "files.hidden" or key == "files.index_limit"
        or key == "files.depth" then
        rules_version = rules_version + 1
        if configured then configure() end
        if not zwei.headless then watch() end
      end
    end)
  end,
}
