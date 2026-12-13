local fs, path = zwei.fs, zwei.path
local M = {}

function M.absolute(p)
  if type(p) ~= "string" then return nil end
  p = path.expand(p)
  if p:sub(1, 1) ~= "/" or p:find("%z") then return nil end
  local parts = {}
  for part in p:gmatch("[^/]+") do
    if part == ".." then return nil end
    if part ~= "." then parts[#parts + 1] = part end
  end
  return "/" .. table.concat(parts, "/")
end

local function lower(s)
  if s:find("[\128-\255]") then return zwei.str.case(s, "lower") end
  return s:lower()
end

-- Folders match regardless of case, as on a default Mac volume and in the file index.
local function within(p, dir)
  if p == dir or dir == "/" then return true end
  p, dir = lower(p), lower(dir)
  return p == dir or p:sub(1, #dir + 1) == dir .. "/"
end

--- `dir` (inside `root`) spelled as it is on disk, or nil when it isn't there.
local function ondisk(dir, root)
  local real, skip = root, select(2, root:gsub("[^/]+", ""))
  for part in dir:gmatch("[^/]+") do
    if skip > 0 then
      skip = skip - 1
    else
      local want, hit = lower(part)
      for _, e in ipairs(fs.list(real, { hidden = true }) or {}) do
        if e.name == part then hit = part break end
        if not hit and lower(e.name) == want then hit = e.name end
      end
      if not hit then return nil end
      real = (real == "/" and "" or real) .. "/" .. hit
    end
  end
  return real
end

local bundles <const> = { app = true, bundle = true, framework = true, photoslibrary = true, xcodeproj = true, pkg = true }

local function stat(p, stats)
  if stats[p] == nil then stats[p] = fs.stat(p) or false end
  return stats[p]
end

local function allowed(p, root, rules, folder, stats)
  for _, s in ipairs(rules.skip) do
    if s:sub(1, 1) == "/" and within(p, s) then return false end
  end
  if p == root then return folder and stat(root, stats) end
  local prefix = root == "/" and "" or root
  -- The scanner reads the root at depth zero and still emits children at its final depth.
  local limit = rules.depth + (folder and 0 or 1)
  local depth, info, bundle = 0
  for part in p:sub(#prefix + 1):gmatch("[^/]+") do
    depth = depth + 1
    if depth > limit or bundle or (not rules.hidden and part:sub(1, 1) == ".") then return false end
    for _, s in ipairs(rules.skip) do if s == part then return false end end
    prefix = prefix .. "/" .. part
    info = stat(prefix, stats)
    if not info or info.link then return false end
    bundle = info.dir and bundles[path.ext(part)]
  end
  return (not folder or not bundle) and info
end

local function metadata(e)
  local m = fs.stat(e.path)
  e.mtime, e.size = m and m.mtime or 0, m and not e.dir and m.size or -1
end

function M.sorted(entries, text, sort, limit, bulk, offset, full, folders_first)
  if offset then
    if #entries <= full then
      limit, offset = full, 0
    else
      offset = math.min(offset, ((#entries - 1) // limit) * limit)
    end
  end
  local first, last = (offset or 0) + 1, (offset or 0) + limit
  local page
  if text ~= "" then
    page = zwei.str.rank(text, entries, "name", limit)
  elseif folders_first or not bulk or sort ~= "name" or offset ~= nil then
    local field = ({ date = "mtime", size = "size" })[sort]
    local names, out = {}, bulk and entries or {}
    for i, e in ipairs(entries) do
      if bulk and field then metadata(e) end
      names[e], out[i] = lower(e.name), e
    end
    table.sort(out, function(a, b)
      if folders_first and a.dir ~= b.dir then return a.dir end
      if field and a[field] ~= b[field] then return a[field] > b[field] end
      if names[a] ~= names[b] then return names[a] < names[b] end
      return a.name < b.name
    end)
    page = table.move(out, first, math.min(#out, last), 1, {})
  else
    page = table.move(entries, first, math.min(#entries, last), 1, {})
  end
  if bulk and (text ~= "" or sort == "name") then
    for _, e in ipairs(page) do metadata(e) end
  end
  return page, offset, offset ~= nil and last < #entries
end

local function locations(a)
  local roots, dirs, seen, stats = {}, {}, {}, {}
  for _, value in ipairs(a.roots) do
    local root = M.absolute(value)
    if root then
      local dir = root
      if a.within then
        if within(a.within, root) then dir = ondisk(a.within, root)
        elseif not within(root, a.within) then dir = nil end
      end
      local info = dir and allowed(dir, root, a, true, stats)
      if info and info.dir then
        roots[#roots + 1] = root
        if not seen[dir] then
          dirs[#dirs + 1], seen[dir] = dir, true
        end
      end
    end
  end
  return { roots = roots, dirs = dirs }
end

local function hits(a)
  local seen, entries, stats = {}, {}, {}
  for _, value in ipairs(a.paths) do
    local p = M.absolute(value)
    if p and not seen[p] and (not a.within or within(p, a.within)) then
      seen[p] = true
      if not a.scope or (lower(path.dir(p)) .. "/"):find(a.scope, 1, true) then
        for _, root in ipairs(a.roots) do
          local info = within(p, root) and allowed(p, root, a, false, stats)
          if info and (not a.folders or info.dir) and
             (not a.extensions or not info.dir and a.extensions[(path.ext(p) or ""):lower()]) then
            entries[#entries + 1] = { path = p, name = path.base(p), dir = info.dir }
            break
          end
        end
      end
    end
  end
  if not a.text or a.text == "" then return table.move(entries, 1, math.min(#entries, a.limit), 1, {}) end
  return zwei.str.rank(a.text, entries, "name", a.limit)
end

local function folders(a)
  local out, seen = {}, {}
  local function add(d, section)
    d = M.absolute(d)
    if d and not seen[d] and fs.stamp(d) then
      seen[d] = true
      out[#out + 1] = { path = d, section = section }
    end
  end
  for _, d in ipairs(a.recent) do
    if #out >= a.limit then break end
    add(d, "Recent")
  end
  for _, d in ipairs(a.locations) do add(d, "Locations") end
  if a.volumes then
    for _, v in ipairs(fs.list("/Volumes")) do
      if v.name ~= "Macintosh HD" and v.dir then add(v.path, "Volumes") end
    end
  end
  return out
end

function M.work(a)
  if a.locations then return folders(a) end
  if a.roots then return a.paths and hits(a) or locations(a) end
  if a.paths then
    local entries = {}
    for i, p in ipairs(a.paths) do
      local st = fs.stat(p)
      entries[i] = { path = p, dir = st and st.dir or false }
    end
    return entries
  end
  local stamp, problem = fs.stamp(a.dir)
  if not stamp then return { error = problem or "Folder is unavailable." } end
  local entries, err = fs.list(a.dir, { hidden = a.hidden })
  if err then return { error = err } end
  local small = #entries <= a.small
  local offset, more
  if small then
    for _, e in ipairs(entries) do metadata(e) end
  else
    entries, offset, more = M.sorted(entries, a.text, a.sort, a.limit, true, a.offset, a.full, a.folders_first)
  end
  return { stamp = fs.stamp(a.dir) == stamp and stamp or nil, entries = entries,
           small = small, offset = offset, more = more }
end

return M
