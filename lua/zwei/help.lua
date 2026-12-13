local N <const> = _zwei_native

local M = {}
local DIR <const> = "zwei/help/"
local cache = {}

function M.slug(s)
  return (s:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
end

local function headings(text)
  local out, used, fence = {}, {}, nil
  local line_no = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    local mark = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
    if mark then
      if not fence then fence = mark
      elseif mark:sub(1, #fence) == fence then fence = nil end
    elseif not fence then
      local hashes, title = line:match("^%s*(#+)%s+(.+)$")
      if hashes and #hashes <= 6 then
        title = title:match("^%s*(.-)%s*$")
        local base = M.slug(title)
        if base == "" then base = "section" end
        local id, n = base, 1
        while used[id] do id, n = base .. "-" .. n, n + 1 end
        used[id] = true
        out[#out + 1] = { level = #hashes, title = title, anchor = id, line = line_no }
      end
    end
  end
  return out
end

local function front(text)
  local meta = {}
  local head, body = text:match("^%-%-%-\n(.-)\n%-%-%-\n(.*)$")
  if head then
    for k, v in head:gmatch("([%w_]+):%s*([^\n]*)") do meta[k] = v end
    text = body
  end
  return meta, text
end

function M.list()
  if cache.list then return cache.list end
  local out = {}
  local names = N.runtime_list(DIR)
  table.sort(names)
  for _, name in ipairs(names) do
    local id = name:match("^" .. DIR .. "%d*%-?([%w-]+)%.md$")
    if id then
      local meta, body = front(N.runtime_read(name) or "")
      local has_outline = meta.generate ~= nil
      if not has_outline then
        for _, h in ipairs(headings(body)) do if h.level > 1 then has_outline = true break end end
      end
      out[#out + 1] = { id = id, file = name, title = body:match("^#%s+([^\n]+)") or id, icon = meta.icon or "book",
                        summary = meta.summary or "", generate = meta.generate,
                        has_outline = has_outline }
    end
  end
  cache.list = out
  return out
end

local function find(id)
  for _, p in ipairs(M.list()) do
    if p.id == id then return p end
  end
end

-- Annotations ----------------------------------------------------------------

local function split_type(s)
  s = s:gsub("^%s+", "")
  local depth, quote, i = 0, nil, 1
  while i <= #s do
    local c = s:sub(i, i)
    if quote then
      if c == quote then quote = nil end
    elseif c == '"' or c == "'" or c == "`" then quote = c
    elseif c:match("[%(%[{<]") then depth = depth + 1
    elseif c:match("[%)%]}>]") then depth = depth - 1
    elseif c == " " and depth <= 0 then
      local prev = s:sub(1, i - 1):match("(%S)%s*$") or " "
      local next = s:sub(i):match("^%s*(%S)") or " "
      if not prev:match("[:|,]") and next ~= "|" then break end
    end
    i = i + 1
  end
  return s:sub(1, i - 1), (s:sub(i):gsub("^%s+", ""))
end

local function describe(doc)
  local out = {}
  for l in (doc or ""):gmatch("[^\n]+") do
    if not l:match("^%-%-%-@") then
      local t = l:gsub("^%-%-%-%s?", "")
      if t ~= "" then out[#out + 1] = t end
    end
  end
  return table.concat(out, " ")
end

local function owner(e)
  local name = e.name
  local base = name:match("^(.*)[:]") or name:match("^(.*)%.[%w_]+$")
  return base or "zwei"
end

local FILES <const> = { "zwei.lua", "bar.lua", "gfx.lua", "zwei/flow.lua", "kit.lua" }

local function fields(doc)
  local out = {}
  for l in (doc or ""):gmatch("[^\n]+") do
    local rest = l:match("^%-%-%-@field%s+(.*)$")
    if rest then
      local name, r = rest:match("^(%S+)%s+(.*)$")
      if name then
        local t, desc = split_type(r)
        out[#out + 1] = { name = name, type = t, desc = desc }
      end
    end
  end
  return out
end

local function code(s) return "`" .. s:gsub("`", "'") .. "`" end

function M.api()
  local entries = N.types_entries()
  local mods, order, types = {}, {}, {}
  local classes = {}
  for _, e in ipairs(entries) do
    if e.sig:match("^class ") then classes[e.name] = e end
  end
  for _, e in ipairs(entries) do
    if e.file == "kit.lua" and not e.name:match("^kit%.") and not e.name:match("^zwei%.kit") and not e.name:match("^zwei%.Kit") then
      -- per-kit typed wrappers are covered by the Kit Reference
    elseif e.sig:match("^class ") or e.sig:match("^alias ") then
      types[#types + 1] = e
    else
      local m = owner(e)
      if m == "kit" then m = "zwei.kit" end
      if not mods[m] then
        mods[m] = { name = m, list = {}, file = e.file }
        order[#order + 1] = m
      end
      table.insert(mods[m].list, e)
    end
  end
  local rank = {}
  for i, f in ipairs(FILES) do rank[f] = i end
  table.sort(order, function(a, b)
    local fa, fb = rank[mods[a].file] or 9, rank[mods[b].file] or 9
    if a == "zwei" or b == "zwei" then return a == "zwei" end
    if fa ~= fb then return fa < fb end
    return a < b
  end)
  local out = {}
  local function add(s) out[#out + 1] = s end
  for _, m in ipairs(order) do
    local mod = mods[m]
    add("## " .. m)
    add("")
    local cls = classes[m]
    local d = cls and describe(cls.doc) or ""
    if d ~= "" then add(d) add("") end
    for _, e in ipairs(mod.list) do
      local desc = describe(e.doc)
      local sig = e.sig:gsub("^async ", "")
      local tag = e.sig:match("^async ") and " *async*" or ""
      add("- " .. code(sig) .. tag .. (desc ~= "" and (" — " .. desc) or ""))
    end
    add("")
  end
  add("## Types")
  add("")
  table.sort(types, function(a, b) return a.name < b.name end)
  for _, e in ipairs(types) do
    if e.sig:match("^alias ") then
      local t, desc = e.sig:match("^alias %S+ = (.-)%s+%-%-%s+(.*)$")
      t = t or e.sig:match("^alias %S+ = (.*)$")
      add("### " .. e.name)
      add("")
      add(code(t) .. (desc and (" — " .. desc) or ""))
      add("")
    elseif not mods[e.name] then
      add("### " .. e.name)
      add("")
      local d = describe(e.doc)
      if d ~= "" then add(d) add("") end
      for o in (e.doc or ""):gmatch("%-%-%-@overload%s+([^\n]+)") do add("- Callable: " .. code(o)) end
      for _, f in ipairs(fields(e.doc)) do
        add("- " .. code(f.name .. ": " .. f.type) .. (f.desc ~= "" and (" — " .. f.desc) or ""))
      end
      add("")
    end
  end
  return table.concat(out, "\n")
end

local function kind(p)
  local t = p.type or "any"
  if p.choices then t = table.concat(p.choices, "|") end
  return p.name .. (p.optional and "?" or "") .. ": " .. t
end

function M.kits()
  local list = require("zwei.kit").meta()
  local groups, order = {}, {}
  for _, k in ipairs(list) do
    local g = k.group or "Other"
    if not groups[g] then groups[g] = {} order[#order + 1] = g end
    table.insert(groups[g], k)
  end
  local out = {}
  local function add(s) out[#out + 1] = s end
  for _, g in ipairs(order) do
    add("## " .. g)
    add("")
    table.sort(groups[g], function(a, b) return a.title < b.title end)
    for _, k in ipairs(groups[g]) do
      add("### " .. k.title)
      add("")
      local needs = {}
      for _, a in ipairs(k.apps or {}) do needs[#needs + 1] = "app " .. code(a) end
      for _, c in ipairs(type(k.cli) == "table" and k.cli or { k.cli }) do needs[#needs + 1] = "command " .. code(c) end
      add(code('kit.get("' .. k.name .. '")') .. " — " .. (k.summary or "") ..
          (#needs > 0 and (" Needs " .. table.concat(needs, " or ") .. ".") or ""))
      add("")
      for _, a in ipairs(k.actions or {}) do
        local ps = {}
        for _, p in ipairs(a.params or {}) do ps[#ps + 1] = kind(p) end
        local sig = a.name .. "{" .. table.concat(ps, ", ") .. "}"
        local ret = a.returns and (" → " .. a.returns) or ""
        add("- " .. code(sig) .. " " .. a.title .. (a.kind == "source" and " (list)" or "") .. ret)
      end
      add("")
    end
  end
  return table.concat(out, "\n")
end

local function value(v)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) == "table" then return "{…}" end
  return tostring(v)
end

function M.blocks()
  require("zwei.flow")
  local cat = zwei._rpc["flow.kinds"]()
  local out, group = {}, nil
  local function add(s) out[#out + 1] = s end
  for _, k in ipairs(cat) do
    if k.group ~= group then
      group = k.group
      add("## " .. (group or "Other"))
      add("")
    end
    local args = {}
    for _, f in ipairs(k.fields or {}) do
      if f.key then
        args[#args + 1] = f.key .. " = " .. (f.default ~= nil and value(f.default) or "…")
      else
        args[#args + 1] = f.name or "?"
      end
    end
    local sig = "f:" .. k.kind .. (#args > 0 and (" { " .. table.concat(args, ", ") .. " }") or " {}")
    local ports = k.ports or { "out" }
    local extra = (#ports > 1 or ports[1] ~= "out") and (" Ports: " .. table.concat(ports, ", ") .. ".") or ""
    add("- **" .. k.title .. "** " .. code(sig) .. " — " .. (k.summary or "") .. extra)
  end
  return table.concat(out, "\n")
end

-- CLI reference ----------------------------------------------------------------

function M.fetch_cli(cb)
  if cache.cli or cache.cli_busy then return end
  local bin = zwei.sys.cli()
  if not bin then return end
  cache.cli_busy = true
  zwei.sh({ bin, "help", "cli", "--print" }, { timeout = 10 }, function(out)
    cache.cli_busy = false
    if out and out ~= "" then
      cache.cli = out:gsub("^#[^\n]*\n+", "")
      cache.cli_index = nil
      if cb then cb() end
    end
  end)
end

-- Pages ------------------------------------------------------------------------

local GEN <const> = {
  api = function() return M.api() end,
  kits = function() return M.kits() end,
  blocks = function() return M.blocks() end,
  cli = function()
    if cache.cli then return cache.cli end
    M.fetch_cli()
    return "Run `zwei help cli --print` in a terminal to print this reference."
  end,
}

function M.page(id)
  local p = find(id)
  if not p then return nil end
  cache.pages = cache.pages or {}
  if cache.pages[id] then return cache.pages[id] end
  local _, body = front(N.runtime_read(p.file) or "")
  if p.generate and GEN[p.generate] then
    local ok, gen = pcall(GEN[p.generate])
    body = body:gsub("%s+$", "") .. "\n\n" .. (ok and gen or ("The reference could not be generated: " .. tostring(gen)))
  end
  body = body:gsub("%s+$", "") .. "\n"
  if p.generate ~= "cli" or cache.cli then cache.pages[id] = body end
  return body
end

-- Search -----------------------------------------------------------------------

local function plain(s)
  return (s:gsub("```[^\n]*", ""):gsub("%[([^%]]*)%]%([^%)]*%)", "%1"):gsub("[*_`>|#]", ""):gsub("%s+", " "))
end

function M.sections(id)
  local text = M.page(id) or ""
  local p = find(id)
  local out = {}
  local cur = { page = id, page_title = p.title, title = p.title, anchor = "", level = 1, lines = {} }
  out[1] = cur
  local hs, next_heading, number = headings(text), 1, 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    number = number + 1
    local h = hs[next_heading]
    if h and h.line == number then next_heading = next_heading + 1 else h = nil end
    if h and h.level > 1 then
      cur = { page = id, page_title = p.title, title = h.title, anchor = h.anchor, level = h.level, lines = {} }
      out[#out + 1] = cur
    elseif not (#out == 1 and line:match("^#%s")) then
      table.insert(cur.lines, line)
    end
  end
  for _, s in ipairs(out) do
    s.md = table.concat(s.lines, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
    s.lines = nil
    s.text = plain(s.md)
  end
  return out
end

local function entries(s)
  local out = {}
  for line in s.md:gmatch("[^\n]+") do
    local sig, rest = line:match("^%- %*?%*?[^`]-`([^`]+)`(.*)$")
    if sig then out[#out + 1] = { sig = sig, desc = (plain(rest):gsub("^%s*", ""):gsub("^\226\128\148", "", 1):gsub("^%-?%s*", "", 1)) } end
  end
  return out
end

local function index(kind)
  local key = kind .. "_index"
  if cache[key] then return cache[key] end
  local idx = {}
  for _, p in ipairs(M.list()) do
    local sections
    if kind == "guides" then
      if p.generate then
        sections = { { title = p.title, anchor = "", level = 1, md = p.summary, text = p.summary } }
      else
        sections = M.sections(p.id)
      end
    elseif kind == "reference" and p.generate and p.generate ~= "cli" then
      sections = M.sections(p.id)
    elseif kind == "cli" and p.generate == "cli" then
      sections = M.sections(p.id)
    end
    for _, s in ipairs(sections or {}) do
      if s.text ~= "" or s.level > 1 then
        idx[#idx + 1] = { page = p.id, page_title = p.title, title = s.title, anchor = s.anchor, md = s.md,
                          hay = s.text:lower(), head = s.title:lower(), book = p.title:lower(), icon = p.icon }
      end
      if kind == "reference" then
        for _, e in ipairs(entries(s)) do
          idx[#idx + 1] = { page = p.id, page_title = p.title, title = e.sig, anchor = s.anchor, entry = true,
                            md = "`" .. e.sig .. "`\n\n" .. e.desc, hay = e.desc:lower(), head = e.sig:lower(),
                            book = p.title:lower(), icon = p.icon }
        end
      end
    end
  end
  cache[key] = idx
  return idx
end

local STOP <const> = {}
for w in ([[a an and are as at be by can do does for from how i if in into is it me my of on or so the
  there this to use using what when where which who why will with you your zwei]]):gmatch("%a+") do STOP[w] = true end

local function words(q)
  local out = {}
  for w in q:lower():gmatch("[%w_.:]+") do
    if not STOP[w] then
      local word = #w > 4 and w:gsub("ies$", "y"):gsub("([^s])s$", "%1"):gsub("ing$", "") or w
      if #word >= 1 then out[#out + 1] = word end
    end
  end
  return out
end

local function hits(hay, w)
  local n, i = 0, 1
  while n < 6 do
    local s, e = hay:find(w, i, true)
    if not s then break end
    n, i = n + 1, e + 1
  end
  return n
end

local function wordstart(hay, w)
  local s = hay:find(w, 1, true)
  while s do
    if s == 1 or hay:sub(s - 1, s - 1):match("[^%w]") then return true end
    s = hay:find(w, s + 1, true)
  end
  return false
end

function M.search(q, limit, guides_only)
  local ws = words(q or "")
  if #ws == 0 then return {} end
  local phrase = (q or ""):lower():gsub("[?!.]+%s*$", ""):gsub("^%s+", "")
  local out = {}
  local function scan(s)
    local score, ok = 0, true
    for _, w in ipairs(ws) do
      local h = s.head:find(w, 1, true)
      local b = hits(s.hay, w)
      local p = s.book:find(w, 1, true)
      if not h and b == 0 and not p then ok = false break end
      if h then score = score + (wordstart(s.head, w) and 14 or 8) end
      if p then score = score + 3 end
      if b > 0 then score = score + 2 + b * 0.6 + (wordstart(s.hay, w) and 1 or 0) end
    end
    if ok then
      if #phrase > 3 and s.head:find(phrase, 1, true) then score = score + 20 end
      if #ws > 1 and #phrase > 3 and s.hay:find(phrase, 1, true) then score = score + 8 end
      if s.head == phrase then score = score + 30 end
      if s.entry then score = score - 2 end
      if s.page == "kits" or s.page == "blocks" then score = score - 1 end
      score = score - math.min(#s.hay, 4000) / 2000
      out[#out + 1] = { s = s, score = score }
    end
  end
  for _, s in ipairs(index("guides")) do scan(s) end
  if not guides_only then
    for _, s in ipairs(index("reference")) do scan(s) end
    if cache.cli then for _, s in ipairs(index("cli")) do scan(s) end end
  end
  table.sort(out, function(a, b) return a.score > b.score end)
  local res = {}
  for i = 1, math.min(#out, limit or 20) do
    local s = out[i].s
    res[i] = { page = s.page, page_title = s.page_title, title = s.title, anchor = s.anchor, score = out[i].score,
               snippet = M.snippet(s, ws), md = s.md, icon = s.icon }
  end
  return res
end

function M.snippet(s, ws)
  local text = plain(s.md)
  local at
  for _, w in ipairs(ws or {}) do
    at = text:lower():find(w, 1, true)
    if at then break end
  end
  at = at or 1
  local from = math.max(1, at - 40)
  if from > 1 then from = (text:find(" ", from, true) or from) + 1 end
  while text:byte(from) and text:byte(from) & 0xc0 == 0x80 do from = from + 1 end
  local last = math.min(#text, from + 140)
  while text:byte(last + 1) and text:byte(last + 1) & 0xc0 == 0x80 do last = last - 1 end
  local s2 = text:sub(from, last)
  if last < #text then s2 = s2:gsub("%s+%S*$", "") end
  return (from > 1 and "…" or "") .. s2 .. (last < #text and "…" or "")
end

function M.resolve(topic)
  topic = (topic or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if topic == "" then
    local first = M.list()[1]
    return first and { page = first.id }
  end
  local page, anchor = topic:match("^([%w-]+)#([%w-]+)$")
  if page and find(page) then return { page = page, anchor = anchor } end
  local t = topic:lower()
  for _, p in ipairs(M.list()) do
    if p.id == t or p.title:lower() == t then return { page = p.id } end
  end
  local h = M.search(topic, 1)[1]
  if h then return { page = h.page, anchor = h.anchor ~= "" and h.anchor or nil } end
end

function M.open(topic, anchor)
  local r = (anchor or topic == "about") and { page = topic, anchor = anchor } or M.resolve(topic) or {}
  N.host("help.open", { page = r.page, anchor = r.anchor, query = (not r.page) and topic or nil })
end

-- For agents -------------------------------------------------------------------

function M.guide() return M.page("lua") end

function M.agents()
  local parts = {}
  for _, id in ipairs { "lua", "api", "kits", "blocks" } do
    local p = find(id)
    if p then
      local body = M.page(id):gsub("^#%s+[^\n]*\n", "")
      parts[#parts + 1] = "# " .. p.title .. "\n" .. body:gsub("\n(#+ )", "\n#%1")
    end
  end
  return table.concat(parts, "\n\n")
end

function M.llms()
  local out = { "# Zwei", "",
    "> Zwei is a keyboard launcher for macOS 26. A Rust engine embeds Lua 5.4; commands, sources, settings, " ..
    "workflows and mini-apps are Lua. Pages below are served as MCP resources `zwei://help/<id>` and by `zwei help <id>`.", "",
    "## Docs", "" }
  for _, p in ipairs(M.list()) do
    out[#out + 1] = "- [" .. p.title .. "](zwei://help/" .. p.id .. "): " .. p.summary
  end
  out[#out + 1] = ""
  out[#out + 1] = "## API"
  out[#out + 1] = ""
  for _, e in ipairs(N.types_entries()) do
    if not (e.file == "kit.lua" and not e.name:match("^kit%.")) then out[#out + 1] = "- " .. e.sig end
  end
  return table.concat(out, "\n") .. "\n"
end

-- RPC --------------------------------------------------------------------------

zwei._rpc["help.pages"] = function() return M.list() end
zwei._rpc["help.outline"] = function(a) return headings(M.page(a.id) or "") end
zwei._rpc["help.page"] = function(a)
  local id = a and a.id or ""
  local p = find(id)
  if not p then return nil end
  local text = M.page(id)
  return { id = id, title = p.title, icon = p.icon, text = text, headings = headings(text),
           loading = p.generate == "cli" and cache.cli_busy or nil }
end
zwei._rpc["help.search"] = function(a) return M.search(a and a.query or "", a and a.limit or 30) end
zwei._rpc["help.resolve"] = function(a) return M.resolve(a and a.topic) end
zwei._rpc["help.open"] = function(a) M.open(a and (a.topic or a.page), a and a.anchor) return true end
zwei._rpc["help.agents"] = function() return M.agents() end
zwei._rpc["help.llms"] = function() return M.llms() end

return M
