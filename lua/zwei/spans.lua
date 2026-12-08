-- zwei.spans: highlight ranges in the query text, from packages, pushed views and source prefixes.
local N <const> = _zwei_native

local M = {}

M.kinds = { "number", "operator", "unit", "function", "variable", "keyword", "date", "entity", "prefix", "comment" }
local KIND <const> = {}
for _, k in ipairs(M.kinds) do KIND[k] = true end

local owners, views, warned = {}, {}, {}
local prefixes, keywords

---Highlight root queries with `fn(text) -> spans|nil`; one spanner per owner, replaced when added again.
function M.add(owner, fn)
  for i, e in ipairs(owners) do
    if e[1] == owner then
      owners[i][2] = fn
      return
    end
  end
  owners[#owners + 1] = { owner, fn }
end

function M.remove(owner)
  for i = #owners, 1, -1 do
    if owners[i][1] == owner then table.remove(owners, i) end
  end
end

---Highlight the queries of a pushed view.
function M.view(id, fn) views[id] = fn end

zwei.on("pkg.change", function() prefixes = nil end)
zwei.option.watch("launcher.keywords", function() keywords = nil end)

local function sources()
  if prefixes then return prefixes end
  prefixes = {}
  local pkg = require "zwei.pkg"
  for _, p in ipairs(pkg.list()) do
    local spec = p.enabled and pkg.get(p.name).spec
    for _, s in ipairs(spec and spec.sources or {}) do
      if type(s.prefix) == "string" and s.prefix ~= "" then prefixes[#prefixes + 1] = s.prefix end
    end
  end
  table.sort(prefixes, function(a, b) return #a > #b end)
  return prefixes
end

-- A source prefix ("> ls", "'notes") or a keyword that expands to one ("sh ls", "google cats").
local function prefix(text)
  for _, p in ipairs(sources()) do
    if text:sub(1, #p) == p then
      local tight = #p == 1 and p:find("%W")
      if tight or text:find("^%s", #p + 1) then return { 1, #p, "prefix" } end
    end
  end
  local word = text:match("^(%S+) ")
  if not word then return nil end
  keywords = keywords or N.opt_get("launcher.keywords") or {}
  if type(keywords[word:lower()]) == "string" then return { 1, #word, "prefix" } end
end

local function collect(out, owner, fn, text, rank)
  local ok, list = pcall(fn, text)
  if not ok then
    if not warned[owner] then
      warned[owner] = true
      zwei.log.warn("spans " .. owner .. ": " .. tostring(list))
    end
    return
  end
  if type(list) ~= "table" then return end
  local n = #text
  for _, s in ipairs(list) do
    local i, j, k = math.tointeger(s[1] or s.i), math.tointeger(s[2] or s.j), s[3] or s.kind
    if i and j and i >= 1 and j >= i and j <= n and KIND[k] then out[#out + 1] = { i, j, k, rank } end
  end
end

-- Earlier spanners win, then longer spans; overlaps are dropped.
local function merge(list)
  table.sort(list, function(a, b)
    if a[4] ~= b[4] then return a[4] < b[4] end
    if a[2] - a[1] ~= b[2] - b[1] then return a[2] - a[1] > b[2] - b[1] end
    return a[1] < b[1]
  end)
  local out = {}
  for _, s in ipairs(list) do
    local free = true
    for _, t in ipairs(out) do
      if s[1] <= t[2] and t[1] <= s[2] then free = false break end
    end
    if free then out[#out + 1] = { s[1], s[2], s[3] } end
  end
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

---Spans for text in the current view: sorted, non-overlapping `{ i, j, kind }`, 1-based inclusive bytes.
function M.of(text)
  if type(text) ~= "string" or text == "" then return {} end
  local out, id = {}, N.view_id()
  if id then
    local fn = views[id]
    if fn then collect(out, "view", fn, text, 1) end
  else
    if next(views) then views = {} end
    local p = prefix(text)
    if p then return { p } end
    for r, e in ipairs(owners) do collect(out, e[1], e[2], text, r) end
  end
  return merge(out)
end

---Flat `{ loc, len, kind, … }` with 0-based UTF-16 offsets, as the host draws them.
function M.flat(text, spans)
  local out = {}
  if not spans or #spans == 0 then return out end
  local map
  if text:find("[\128-\255]") then
    map = {}
    local u = 0
    local ok = pcall(function()
      for p, c in utf8.codes(text) do
        map[p] = u
        u = u + (c >= 0x10000 and 2 or 1)
      end
    end)
    if not ok then map = nil else map[#text + 1] = u end
  end
  local function at(b)
    if not map then return b - 1 end
    while not map[b] and b <= #text do b = b + 1 end
    return map[b] or map[#text + 1]
  end
  for _, s in ipairs(spans) do
    local a, b = at(s[1]), at(s[2] + 1)
    if b > a then
      out[#out + 1], out[#out + 2], out[#out + 3] = a, b - a, s[3]
    end
  end
  return out
end

---JSON for the host: `[loc,len,"kind",…]`, or nil when there is nothing to draw.
function M.json(text)
  local f = M.flat(text, M.of(text))
  if #f == 0 then return nil end
  for i = 3, #f, 3 do f[i] = '"' .. f[i] .. '"' end
  return "[" .. table.concat(f, ",") .. "]"
end

zwei._spans = M.json

return M
