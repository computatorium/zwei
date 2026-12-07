local task <const> = zwei._task

local M = {}
local util = {}
M.util = util

local CATALOG <const> = [[
Apple: finder music podcasts tv notes reminders calendar contacts mail messages facetime maps photos preview quicktime
  shortcuts settings system textedit books news weather stocks voicememos findmy home freeform passwords
Browsers: safari chrome arc brave edge firefox orion
Editors: xcode vscode cursor zed sublime nova textmate idea phpstorm webstorm pycharm goland rubymine clion rider
  datagrip emacs nvim
Terminals: terminal iterm ghostty warp
Productivity: fantastical todoist things obsidian notion onepassword
Communication: slack discord teams zoom
Media & Design: spotify figma
Utilities: ice bruno onedrive keka unarchiver
Developer: brew git gh docker node python jq ffmpeg tailscale cargo go
]]

local GROUPS, BUILTIN = {}, {}
local order, specs, kits = {}, {}, {}
do
  local g
  for line in CATALOG:gmatch("[^\n]+") do
    local head, rest = line:match("^(%S[^:]*):(.*)$")
    if head then
      g = head
      GROUPS[#GROUPS + 1] = g
    end
    for name in (rest or line):gmatch("%S+") do
      BUILTIN[name] = g
      order[#order + 1] = name
    end
  end
  GROUPS[#GROUPS + 1] = "Apps"
  GROUPS[#GROUPS + 1] = "Command Line"
end

local TYPES <const> = { string = true, number = true, bool = true, enum = true, file = true, url = true, date = true,
                        duration = true }
local RESERVED <const> = { define = true, get = true, list = true, available = true, meta = true, run = true,
                           command = true, source = true, items = true, view = true, util = true, types = true,
                           show = true }

local function title(s) return (s:gsub("^%l", string.upper)) end

local function list(v)
  if v == nil then return {} end
  return type(v) == "table" and v or { v }
end

local function param(p, owner)
  local name = p[1] or p.name
  local kind = p[2] or p.type or "string"
  assert(TYPES[kind], owner .. ": unknown param type " .. tostring(kind))
  return {
    name = name, type = kind, title = p[3] or p.title or title(name), default = p.default, choices = p.choices,
    optional = p.opt or p.optional or p.default ~= nil, hint = p.hint, dir = p.dir,
  }
end

local function entry(s, e, kind)
  local name = e[1] or e.name
  local owner = s.name .. "." .. tostring(name)
  assert(type(name) == "string" and name:match("^[%a_][%w_]*$"), owner .. ": bad action name")
  local params = {}
  for i, p in ipairs(e.params or {}) do params[i] = param(p, owner) end
  return {
    name = name, title = e[2] or e.title or title(name), kind = kind, params = params, returns = e.returns,
    summary = e.summary, run = assert(e.run, owner .. ": missing run"), item = e.item, needs = e.needs, icon = e.icon,
    ttl = e.ttl, show = e.show, keywords = e.keywords,
  }
end

local function group(s)
  local ids = list(s.app)
  if #ids == 0 then return "Command Line" end
  return ids[1]:find("^com%.apple%.") and "Apple" or "Apps"
end

local function normalize(s)
  assert(type(s) == "table" and type(s.name) == "string", "a kit needs a name")
  assert(not RESERVED[s.name], "reserved kit name " .. s.name)
  s.title = s.title or title(s.name)
  s.ids = list(s.app)
  s.group = s.group or BUILTIN[s.name] or group(s)
  local artwork = s.icon
  s.icon = s.icon or (s.ids[1] and "bundle:" .. s.ids[1]) or "symbol:terminal"
  s.entries, s.index = {}, {}
  for _, e in ipairs(s.actions or {}) do s.entries[#s.entries + 1] = entry(s, e, "action") end
  for _, e in ipairs(s.sources or {}) do s.entries[#s.entries + 1] = entry(s, e, "source") end
  for _, e in ipairs(s.entries) do
    if BUILTIN[s.name] and not artwork and s.ids[1] and not e.icon then
      e.icon = e.kind == "source" and "symbol:list.bullet" or "symbol:bolt"
    end
    assert(not s.index[e.name], s.name .. ": duplicate action " .. e.name)
    s.index[e.name] = e
  end
  return s
end

local function spec(name)
  local s = specs[name]
  if s then return s end
  if not BUILTIN[name] then return nil end
  s = normalize(require("zwei.kit." .. name))
  specs[name] = s
  return s
end

local function probe(s)
  local reason, fix
  if #s.ids > 0 or s.cli then
    local found = false
    for _, id in ipairs(s.ids) do
      if zwei.has("app:" .. id) then found = true break end
    end
    if not found and s.cli then
      local ok, r, f = zwei.has("cli:" .. s.cli)
      found = ok
      if not ok and #s.ids == 0 then reason, fix = r, f end
    end
    if not found then
      reason = reason or (s.title .. " isn't installed")
      if not fix and s.url then
        fix = { "Get " .. s.title, function() zwei.open(s.url) end }
      end
      return false, reason, fix
    end
  end
  if s.needs then return zwei.has(s.needs) end
  return true
end

zwei.has.define("kit", function(name)
  local s = spec(name)
  if not s then return false, "No kit named " .. name end
  return probe(s)
end)

local function check(s, e, level)
  local ok, reason = zwei.has("kit:" .. s.name)
  if ok and e and e.needs then ok, reason = zwei.has(e.needs) end
  if not ok then
    reason = reason or "unavailable"
    error(reason:find(s.title, 1, true) == 1 and reason or (s.title .. ": " .. reason), level + 1)
  end
end

local function coerce(p, v, owner)
  local k = p.type
  if k == "number" then
    local n = tonumber(v)
    if not n then error(owner .. ": " .. p.name .. " must be a number", 0) end
    return n
  elseif k == "bool" then
    if type(v) == "string" then return ({ ["true"] = true, yes = true, on = true, ["1"] = true })[v:lower()] or false end
    return v and v ~= 0 or false
  elseif k == "enum" then
    local want = tostring(v):lower()
    for _, c in ipairs(p.choices or {}) do
      if c:lower() == want then return c end
    end
    error(owner .. ": " .. p.name .. " must be one of " .. table.concat(p.choices or {}, ", "), 0)
  elseif k == "file" then
    return zwei.path.expand(tostring(v))
  elseif k == "url" then
    local s = zwei.str.trim(tostring(v))
    if not s:find("^%a[%w+.-]*:") and s:find("^[%w-]+%.[%a]") then s = "https://" .. s end
    return s
  elseif k == "date" then
    return util.date(v)
  elseif k == "duration" then
    local n = type(v) == "number" and v or zwei.time.parse(v)
    if not n then error(owner .. ": can't read duration " .. tostring(v), 0) end
    return n
  end
  return tostring(v)
end

local function bind(s, e, ...)
  local owner = s.name .. "." .. e.name
  local n, first = select("#", ...), ...
  local p = {}
  if n == 1 and type(first) == "table" and getmetatable(first) == nil then
    for k, v in pairs(first) do p[k] = v end
  else
    for i, d in ipairs(e.params) do p[d.name] = (select(i, ...)) end
  end
  for _, d in ipairs(e.params) do
    local v = p[d.name]
    if v == "" and d.optional then v = nil end
    if v == nil then v = d.default end
    if v == nil and not d.optional then error(owner .. ": missing " .. d.name, 0) end
    if v ~= nil then p[d.name] = coerce(d, v, owner) end
  end
  return p
end

local function invoke(s, e, p)
  if task.current() then return e.run(p) end
  local t = task.go(e.run, p)
  if not t:done() then return t end
  if t.err then error(t.err, 0) end
  return table.unpack(t.result, 1, t.result.n)
end

local Kit = {}
Kit.__index = function(k, key)
  error("kit " .. getmetatable(k).__name .. " has no action " .. tostring(key), 2)
end

local function build(s)
  local k = {}
  for _, e in ipairs(s.entries) do
    k[e.name] = function(...)
      check(s, e, 2)
      return invoke(s, e, bind(s, e, ...))
    end
  end
  return setmetatable(k, { __index = Kit.__index, __name = s.name })
end

function M.get(name)
  local k = kits[name]
  if k then return k end
  local s = spec(name)
  if not s then return nil end
  k = build(s)
  kits[name] = k
  return k
end

function M.define(s)
  s = normalize(s)
  if not specs[s.name] and not BUILTIN[s.name] then order[#order + 1] = s.name end
  specs[s.name], kits[s.name] = s, nil
  zwei.has.reset("kit:" .. s.name)
  return M.get(s.name)
end

local function info(s)
  local ok, reason = zwei.has("kit:" .. s.name)
  return { name = s.name, title = s.title, icon = s.icon, group = s.group, summary = s.summary, available = ok,
           reason = reason, actions = #s.entries }
end

local function each(fn, filter)
  local out = {}
  local function add(s)
    if not filter or filter(s.name, s.group, BUILTIN[s.name]) then out[#out + 1] = fn(s) end
  end
  for _, g in ipairs(GROUPS) do
    for _, name in ipairs(order) do
      local s = spec(name)
      if s and s.group == g then add(s) end
    end
  end
  for _, name in ipairs(order) do
    local s = spec(name)
    if s and not zwei.tbl.index(GROUPS, s.group) then add(s) end
  end
  return out
end

function M.list() return each(info) end

function M.available(name)
  if name then return zwei.has("kit:" .. name) end
  return zwei.tbl.filter(M.list(), function(i) return i.available end)
end

local function plain(v)
  if type(v) ~= "table" then return type(v) ~= "function" and v or nil end
  local out = {}
  for k, x in pairs(v) do out[k] = plain(x) end
  return out
end

local function meta(s)
  local ok, reason = zwei.has("kit:" .. s.name)
  local out = {
    name = s.name, title = s.title, icon = s.icon, group = s.group, summary = s.summary, apps = plain(s.ids),
    cli = s.cli, url = s.url, needs = plain(s.needs), available = ok, reason = reason, actions = {},
  }
  for i, e in ipairs(s.entries) do
    out.actions[i] = {
      name = e.name, title = e.title, kind = e.kind, summary = e.summary, returns = e.returns,
      needs = plain(e.needs), params = plain(e.params), list = e.kind == "source",
    }
  end
  return out
end

function M.meta(name)
  if name then
    local s = spec(name)
    return s and meta(s) or nil
  end
  return each(meta)
end

local function lookup(name, action)
  local s = spec(name)
  if not s then error("no kit named " .. tostring(name), 3) end
  local e = s.index[action]
  if not e then error("kit " .. name .. " has no action " .. tostring(action), 3) end
  return s, e
end

function M.run(name, action, params)
  local s, e = lookup(name, action)
  check(s, e, 2)
  return invoke(s, e, bind(s, e, params or {}))
end

local function needs(s, e)
  local n = { "kit:" .. s.name }
  if e.needs then n[2] = e.needs end
  return n
end

local function fallback(row)
  if type(row) ~= "table" then return { title = tostring(row), text = tostring(row) } end
  local t = row.title or row.name or row.id or "?"
  return { title = tostring(t), subtitle = row.subtitle or row.url or row.path, url = row.url, file = row.path,
           text = row.url or row.path or tostring(t) }
end

local function item(s, e, row)
  local it = (e.item or fallback)(row)
  it.icon = it.icon or e.icon or s.icon
  return it
end

local function failure(s, err)
  local msg = tostring(err):gsub("^[^\n]-:%d+: ", ""):match("^[^\n]*")
  return { { title = msg, subtitle = s.title, icon = "symbol:exclamationmark.triangle", disabled = msg } }
end

function M.items(name, src, params)
  local s, e = lookup(name, src)
  local ok, rows = pcall(function()
    check(s, e, 1)
    return e.run(bind(s, e, params or {}))
  end)
  if not ok then return failure(s, rows) end
  local out = {}
  for i, row in ipairs(type(rows) == "table" and rows or {}) do out[i] = item(s, e, row) end
  return out
end

function M.source(name, src, o)
  o = o or {}
  local s, e = lookup(name, src)
  local out = {
    name = o.name or ("kit." .. name .. "." .. src), title = o.title or (s.title .. " " .. e.title),
    icon = o.icon or e.icon or s.icon, prefix = o.prefix, root = o.root, weight = o.weight, actions = o.actions,
    needs = needs(s, e), preview = o.preview,
  }
  if o.query then
    out.min_query, out.debounce = o.min_query or 1, o.debounce or 0.25
    out.query = function(text)
      local p = zwei.tbl.copy(o.params or {})
      p[o.query] = text
      return M.items(name, src, p)
    end
  else
    out.ttl = o.ttl or e.ttl or 15
    out.items = function() return M.items(name, src, o.params) end
  end
  return out
end

local function ask(s, e, p, o)
  local want = {}
  for _, n in ipairs(o.ask or {}) do want[n] = true end
  for _, d in ipairs(e.params) do
    if p[d.name] == nil and not (o.skip and o.skip[d.name]) and ((d.default == nil and not d.optional) or want[d.name]) then
      local v
      local label = d.title .. (d.hint and (" · " .. d.hint) or "")
      if d.type == "enum" then
        local choices = {}
        for i, c in ipairs(d.choices or {}) do choices[i] = { title = c, value = c } end
        local it = zwei.pick(choices, { title = e.title, placeholder = d.title, icon = s.icon })
        v = it and it.value
      elseif d.type == "bool" then
        v = zwei.confirm(e.title .. ": " .. d.title .. "?")
      else
        local def = o.defaults and o.defaults[d.name]
        if type(def) == "function" then def = def() end
        v = zwei.ask(label, { title = s.title .. " · " .. e.title, default = def, icon = s.icon, secret = d.name == "token" })
        if v == "" and d.optional then v = false end
      end
      if v == nil then return nil end
      if v ~= false then p[d.name] = v end
    end
  end
  return p
end

local function lines_view(s, title, text)
  local items = {}
  for line in tostring(text):gmatch("[^\n]+") do
    items[#items + 1] = { title = line, icon = "symbol:text.alignleft", text = line,
                          run = function() zwei.clip.set(line) end }
  end
  zwei.push { title = title, icon = s.icon, items = items }
end

function M.show(s, e, r, o)
  o = o or {}
  if r == nil or r == false or r == true then
    if o.done then zwei.toast(o.done, { icon = s.icon }) end
    return
  end
  local title = s.title .. " · " .. e.title
  if type(r) ~= "table" then
    local text = tostring(r)
    if o.copy then
      zwei.clip.set(text)
      return zwei.toast("Copied " .. zwei.str.truncate(text, 60), { icon = s.icon })
    end
    if text:find("\n") or #text > 140 then return lines_view(s, title, text) end
    return zwei.toast(text ~= "" and text or (o.done or "Done"), { icon = s.icon })
  end
  local items = {}
  if #r > 0 or next(r) == nil then
    for i, row in ipairs(r) do items[i] = item(s, e, row) end
  else
    local keys = zwei.tbl.keys(r)
    table.sort(keys)
    for _, k in ipairs(keys) do
      local v = type(r[k]) == "table" and zwei.inspect(r[k], 1) or tostring(r[k])
      items[#items + 1] = { title = v, subtitle = k, text = v, icon = "symbol:info.circle",
                            run = function() zwei.clip.set(v) end }
    end
  end
  if #items == 0 then return zwei.toast("Nothing found", { icon = s.icon }) end
  zwei.push { title = title, icon = s.icon, items = items }
end

local function searchable(e)
  for _, d in ipairs(e.params) do
    if d.name == "query" then return d end
  end
end

function M.browse(name, src, params, o)
  o = o or {}
  local s, e = lookup(name, src)
  local p = zwei.tbl.copy(params or {})
  local q = searchable(e)
  local view = { title = o.title or (s.title .. " · " .. e.title), icon = o.icon or s.icon,
                 placeholder = o.placeholder or ("Search " .. e.title:lower()) }
  if q and p.query == nil then
    view.query = function(text)
      if text == "" and not q.optional then return {} end
      zwei.wait(0.15)
      local x = zwei.tbl.copy(p)
      x.query = text ~= "" and text or nil
      return M.items(name, src, x)
    end
  else
    view.items = function() return M.items(name, src, p) end
  end
  return zwei.push(view)
end

local function perform(s, e, given, o)
  local p = {}
  for k, v in pairs(given or {}) do p[k] = type(v) == "function" and v() or v end
  local q = e.kind == "source" and searchable(e)
  if q and p.query == nil then o = zwei.tbl.merge(zwei.tbl.copy(o), { skip = { query = true } }) end
  if not ask(s, e, p, o) then return end
  check(s, e, 1)
  if e.kind == "source" then return M.browse(s.name, e.name, p, { title = o.view_title }) end
  local r = e.run(bind(s, e, p))
  M.show(s, e, r, { done = o.done, copy = o.copy })
end

function M.command(name, action, o)
  o = o or {}
  local s, e = lookup(name, action)
  local kw = { s.title, s.name, e.name }
  for _, k in ipairs(e.keywords or {}) do kw[#kw + 1] = k end
  for _, k in ipairs(o.keywords or {}) do kw[#kw + 1] = k end
  return {
    o.title or (s.title .. ": " .. e.title), icon = o.icon or e.icon or s.icon, subtitle = o.subtitle or e.summary,
    keywords = kw, alias = o.alias, needs = needs(s, e), keep_open = o.keep_open,
    run = function(_, args)
      local given = zwei.tbl.merge(zwei.tbl.copy(o.params or {}), args or {})
      local ok, err = pcall(perform, s, e, given, o)
      if not ok then zwei.toast(tostring(err):gsub("^[^\n]-:%d+: ", ""), { kind = "error", icon = s.icon }) end
    end,
  }
end

local function actions_view(s, filter)
  return {
    title = s.title, icon = s.icon, placeholder = "Search " .. s.title .. " actions",
    items = function()
      if filter and not filter(s.name, s.group, BUILTIN[s.name]) then return {} end
      local out = {}
      for _, e in ipairs(s.entries) do
        local args = {}
        for _, d in ipairs(e.params) do args[#args + 1] = d.optional and ("[" .. d.name .. "]") or d.name end
        local ok, reason = zwei.has(needs(s, e))
        out[#out + 1] = {
          title = e.title, subtitle = e.summary or (#args > 0 and table.concat(args, " ") or nil),
          icon = e.icon or s.icon, badge = e.kind == "source" and "list" or nil, disabled = not ok and reason or nil,
          keywords = { e.name }, text = "zwei.kit." .. s.name .. "." .. e.name .. "()",
          run = function()
            if filter and not filter(s.name, s.group, BUILTIN[s.name]) then return false end
            local ok2, err = pcall(perform, s, e, {}, {})
            if not ok2 then zwei.toast(tostring(err):gsub("^[^\n]-:%d+: ", ""), { kind = "error", icon = s.icon }) end
          end,
        }
      end
      return out
    end,
  }
end

function M._view(o)
  return {
    title = o.title or "App Actions", icon = o.icon or "symbol:square.stack.3d.up",
    placeholder = o.placeholder or "Search apps and tools",
    items = function()
      return each(function(s)
        local ok, reason = zwei.has("kit:" .. s.name)
        return {
          title = s.title, subtitle = s.summary, icon = s.icon, badge = #s.entries .. "", section = s.group,
          keywords = { s.name }, disabled = not ok and reason or nil, keep_open = true,
          run = function()
            if o.filter and not o.filter(s.name, s.group, BUILTIN[s.name]) then return false end
            zwei.push(actions_view(s, o.filter))
          end,
        }
      end, o.filter)
    end,
  }
end

function M.view(name)
  if name then return actions_view(assert(spec(name), "no kit named " .. name)) end
  return M._view {}
end

local LUATYPE <const> = { string = "string", number = "number", bool = "boolean", file = "string", url = "string",
                          date = "string|integer", duration = "string|number" }

local function luatype(d)
  if d.type == "enum" then
    local parts = {}
    for i, c in ipairs(d.choices or {}) do parts[i] = string.format("%q", c) end
    return table.concat(parts, "|")
  end
  return LUATYPE[d.type]
end

local HEADER <const> = [=[
---@meta
-- Generated by zwei.kit.types(); regenerate after adding or changing kits.

---@alias zwei.KitParamType "string"|"number"|"bool"|"enum"|"file"|"url"|"date"|"duration"

---@class zwei.KitParam
---@field [1] string name
---@field [2] zwei.KitParamType?
---@field [3] string? title
---@field default any?
---@field opt boolean? optional
---@field choices string[]? for enum
---@field hint string? placeholder shown when prompting
---@field dir boolean? file params that expect a folder

---@class zwei.KitAction
---@field [1] string name (a Lua identifier)
---@field [2] string? title
---@field params zwei.KitParam[]?
---@field returns string? what run returns
---@field summary string?
---@field needs zwei.Needs? extra requirement on top of the kit's
---@field icon zwei.Icon?
---@field keywords string[]?
---@field ttl number? sources: seconds before a launcher source reloads
---@field item fun(row: any): zwei.Item? sources: turns a row into a launcher item
---@field run fun(p: table): any receives params by name, already coerced

---@class zwei.KitSpec
---@field name string identifier, used as zwei.kit.<name>
---@field title string?
---@field app string|string[]? bundle id(s); any installed one makes the kit available
---@field cli string? command on PATH; enough on its own when there is no app
---@field needs zwei.Needs? extra requirement for the whole kit
---@field icon zwei.Icon? defaults to the app icon
---@field group string? section in listings
---@field summary string?
---@field url string? download page offered when unavailable
---@field actions zwei.KitAction[]?
---@field sources zwei.KitAction[]? actions that return searchable lists

---@class zwei.KitInfo
---@field name string
---@field title string
---@field icon zwei.Icon
---@field group string
---@field summary string?
---@field available boolean
---@field reason string? why it is unavailable
---@field actions integer

---@class zwei.KitParamMeta
---@field name string
---@field type zwei.KitParamType
---@field title string
---@field optional boolean
---@field default any?
---@field choices string[]?
---@field hint string?
---@field dir boolean?

---@class zwei.KitActionMeta
---@field name string
---@field title string
---@field kind "action"|"source"
---@field list boolean true for sources
---@field summary string?
---@field returns string?
---@field needs zwei.Needs?
---@field params zwei.KitParamMeta[]

---@class zwei.KitMeta
---@field name string
---@field title string
---@field icon zwei.Icon
---@field group string
---@field summary string?
---@field apps string[] bundle ids
---@field cli string?
---@field url string?
---@field needs zwei.Needs?
---@field available boolean
---@field reason string?
---@field actions zwei.KitActionMeta[]

---App and tool automation. `zwei.kit.<name>.<action>(...)` takes params positionally or as one table.
---Inside a task it returns the result; outside one it starts a task and returns it unless it finished at once.
---Calling an action whose app or tool is missing raises an error with the reason.
---@class zwei.kit
%s
local kit = {}

---Register or replace a kit.
---@param spec zwei.KitSpec
---@return table
function kit.define(spec) end
---The kit, or nil when there is no kit with this name.
---@return table?
function kit.get(name) end
---Every kit with its availability on this Mac, grouped.
---@return zwei.KitInfo[]
function kit.list() end
---Available kits, or whether one kit is available.
---@overload fun(name: string): boolean, string?
---@return zwei.KitInfo[]
function kit.available() end
---Plain metadata (no functions) for every kit, or one kit; used by the workflow editor.
---@overload fun(name: string): zwei.KitMeta?
---@return zwei.KitMeta[]
function kit.meta() end
---Run an action with named params.
---@param name string
---@param action string
---@param params table?
function kit.run(name, action, params) end
---A launcher command for an action; prompts for missing params and shows the result.
---@param o {title: string?, icon: zwei.Icon?, subtitle: string?, keywords: string[]?, alias: string|string[]?, params: table?, ask: string[]?, defaults: table<string, any>?, done: string?, copy: boolean?}?
---@return zwei.Command
function kit.command(name, action, o) end
---A launcher source for a kit source.
---@param o {name: string?, title: string?, icon: zwei.Icon?, prefix: string?, root: boolean?, weight: number?, ttl: number?, params: table?, query: string?, min_query: integer?, debounce: number?}?
---@return zwei.Source
function kit.source(name, src, o) end
---Launcher items for a kit source; errors become one disabled item.
---@return zwei.Item[]
function kit.items(name, src, params) end
---Push a live list view for a kit source (a search field when it takes `query`).
function kit.browse(name, src, params, o) end
---The App Actions view: pick a kit, then an action. With a name, that kit's actions.
---@return zwei.View
function kit.view(name) end
---LuaLS annotations for every kit.
---@return string
function kit.types() end

---Helpers for writing kits.
---@class zwei.kit.util
kit.util = {}
---@param script string AppleScript; extra args reach `on run argv`
---@return string
function kit.util.osa(script, ...) end
---@param script string JXA function body; extra args are `argv`
function kit.util.jxa(script, ...) end
---@return string stdout; raises on failure
function kit.util.sh(argv, o) end
---@return string stdout and stderr combined; raises on failure
function kit.util.exec(argv, o) end
---@return any decoded JSON stdout
function kit.util.json(argv, o) end
---@return any[] one decoded value per line
function kit.util.jsonl(argv, o) end
---`open -b id target`
function kit.util.open(id, target) end
---@return boolean
function kit.util.running(bundle_id) end
---@return integer unix time from "tomorrow 9am", "fri", "in 2h", "2026-12-24 14:30", "17:45"
function kit.util.date(v) end
---@return string argument for the `mkdate` AppleScript handler in kit.util.DATE
function kit.util.asdate(unix) end
---@param keys string[]
---@return table[] records split on \30 and \31
function kit.util.rows(out, keys) end
---Keychain secret shared by kits (zwei.store.secret under "kit"); `secret:<key>` works in needs.
---@return string?
function kit.util.secret(key, value) end
---Run a command in the first available terminal kit (iTerm, Ghostty, Terminal).
function kit.util.term(cmd, dir, app) end
---@return string single-quoted for the shell
function kit.util.shq(s) end
---@return string a free path next to `path` with a new extension
function kit.util.sibling(path, ext, tag) end
---@return string[] non-empty lines
function kit.util.lines(s) end
---@type string AppleScript `mkdate(s)` handler
kit.util.DATE = ""

]=]

function M.types()
  local out, fields = {}, {}
  for _, s in ipairs(each(function(x) return x end)) do
    local cls = "zwei.kit." .. s.name
    fields[#fields + 1] = string.format("---@field %s %s %s", s.name, cls, s.title)
    out[#out + 1] = "---" .. s.title .. (s.summary and (": " .. s.summary) or "")
    out[#out + 1] = "---@class " .. cls
    out[#out + 1] = "local " .. s.name .. " = {}"
    for _, e in ipairs(s.entries) do
      out[#out + 1] = ""
      out[#out + 1] = "---" .. (e.summary or e.title)
      local names, shape = {}, {}
      for _, d in ipairs(e.params) do
        local t = luatype(d)
        if d.optional then t = (d.type == "enum" and ("(" .. t .. ")") or t) .. "?" end
        out[#out + 1] = string.format("---@param %s %s %s", d.name, t, d.title .. (d.hint and (", " .. d.hint) or ""))
        names[#names + 1] = d.name
        shape[#shape + 1] = d.name .. ": " .. t
      end
      if #shape > 0 then out[#out + 1] = "---@overload fun(p: {" .. table.concat(shape, ", ") .. "}): any" end
      if e.kind == "source" then
        out[#out + 1] = "---@return table[] # " .. (e.returns or "rows")
      elseif e.returns then
        out[#out + 1] = "---@return any # " .. e.returns
      end
      out[#out + 1] = string.format("function %s.%s(%s) end", s.name, e.name, table.concat(names, ", "))
    end
    out[#out + 1] = ""
  end
  return HEADER:format(table.concat(fields, "\n")) .. table.concat(out, "\n")
end

-- helpers for kit authors

local N <const> = _zwei_native

function util.running(id) return N.host("app.running.one", { id = id }) ~= nil end

local function clean(err)
  err = tostring(err or "failed"):gsub("^%d+:%d+: ", ""):gsub("^execution error: ", "")
  if err:find("%-1743") then
    return "Zwei isn't allowed to control this app: allow it in Privacy & Security › Automation"
  end
  return (err:gsub("%s*%(%-?%d+%)$", ""))
end

function util.osa(script, ...)
  local args = table.pack(...)
  local argv = {}
  for i = 1, args.n do argv[i] = args[i] == nil and "" or tostring(args[i]) end
  local out, err = zwei.auto.osa(script, { args = argv, timeout = 15 })
  if not out then error(clean(err), 0) end
  return out
end

function util.jxa(script, ...)
  local args = table.pack(...)
  local argv = {}
  for i = 1, args.n do argv[i] = args[i] == nil and "" or tostring(args[i]) end
  local wrapped = "function run(argv){var __r=(function(){" .. script ..
                  "})();return JSON.stringify(__r===undefined?null:__r);}"
  local out, err = zwei.auto.osa(wrapped, { lang = "js", args = argv, timeout = 15 })
  if not out then error(clean(err), 0) end
  if out == "" then return nil end
  local v, derr = zwei.json.decode(out)
  if derr then error("unreadable script result: " .. derr, 0) end
  return v
end

util.DATE = [[
on mkdate(s)
  set w to words of s
  set t to current date
  set day of t to 1
  set year of t to (item 1 of w) as integer
  set month of t to (item 2 of w) as integer
  set day of t to (item 3 of w) as integer
  set time of t to (item 4 of w) as integer
  return t
end mkdate
]]

function util.asdate(unix)
  if not unix then return "" end
  local t = os.date("*t", unix)
  return string.format("%d %d %d %d", t.year, t.month, t.day, t.hour * 3600 + t.min * 60 + t.sec)
end

function util.rows(out, keys)
  local rows = {}
  for rec in (out or ""):gmatch("[^\30]+") do
    if rec:find("%S") then
      local row, i = {}, 0
      for f in (rec .. "\31"):gmatch("([^\31]*)\31") do
        i = i + 1
        if keys[i] then row[keys[i]] = f:gsub("^\n", "") end
      end
      rows[#rows + 1] = row
    end
  end
  return rows
end

function util.sh(argv, o)
  local out, err = zwei.sh(argv, o)
  if not out then error(err or "failed", 0) end
  return out
end

function util.need(v, msg)
  if v == nil or v == false then error(msg, 0) end
  return v
end

function util.run(argv, o) return zwei.proc.run(argv, o) end

function util.exec(argv, o)
  local r = zwei.proc.run(argv, o)
  local out = (r.stdout .. (r.stderr ~= "" and ("\n" .. r.stderr) or "")):gsub("^%s+", ""):gsub("%s+$", "")
  if not r.ok then error(out ~= "" and out or ("exit " .. r.code), 0) end
  return out
end

function util.sibling(path, ext, tag)
  local dir, stem = zwei.path.dir(path), zwei.path.stem(path)
  local out = zwei.path.join(dir, stem .. (tag or "") .. "." .. ext)
  local n = 2
  while zwei.fs.exists(out) do
    out = zwei.path.join(dir, stem .. (tag or "") .. " " .. n .. "." .. ext)
    n = n + 1
  end
  return out
end

function util.json(argv, o)
  local out = util.sh(argv, o)
  if out == "" then return {} end
  local v, err = zwei.json.decode(out)
  if err then error("unreadable output from " .. argv[1] .. ": " .. err, 0) end
  return v
end

function util.jsonl(argv, o)
  local rows = {}
  for line in util.sh(argv, o):gmatch("[^\n]+") do
    local v = zwei.json.decode(line)
    if v then rows[#rows + 1] = v end
  end
  return rows
end

function util.open(id, target)
  local argv = { "open", "-b", id }
  if target then argv[4] = target end
  return util.sh(argv)
end

function util.url(base, query) return zwei.url.build(base, query) end
util.enc = zwei.url.encode

function util.lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do
    if l:find("%S") then out[#out + 1] = l end
  end
  return out
end

function util.secret(key, value)
  local prev = N.owner()
  N.owner("kit")
  local ok, r = pcall(zwei.store.secret, key, value)
  N.owner(prev)
  if value ~= nil then zwei.has.reset("secret") end
  if not ok then error(r, 0) end
  return r
end

zwei.has.define("secret", function(key)
  local v = util.secret(key)
  return v ~= nil and v ~= "", "Needs your " .. key .. " API token", { "Set Token", function()
    zwei.go(function()
      local t = zwei.ask(title(key) .. " API token", { secret = true, placeholder = "Paste the token" })
      if t and t ~= "" then util.secret(key, t) end
    end)
  end }
end)

function util.shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

util.TERMINALS = { "iterm", "ghostty", "terminal" }

function util.term(cmd, dir, app)
  for _, name in ipairs(app and { app } or util.TERMINALS) do
    if zwei.has("kit:" .. name) then return M.get(name).run { cmd = cmd or "", dir = dir } end
  end
  error("no terminal app available", 0)
end

local function clock(s)
  local h, m, ap = s:match("^(%d%d?):?(%d?%d?)%s*([ap]?)m?$")
  if not h then return nil end
  h, m = tonumber(h), tonumber(m) or 0
  if ap == "p" and h < 12 then h = h + 12 end
  if ap == "a" and h == 12 then h = 0 end
  if h > 23 or m > 59 then return nil end
  return h, m
end

local WEEK <const> = { sun = 1, mon = 2, tue = 3, wed = 4, thu = 5, fri = 6, sat = 7 }

function util.date(v)
  if v == nil or v == "" then return nil end
  if type(v) == "number" then return v end
  local s = zwei.str.trim(tostring(v)):lower()
  local now = os.time()
  local t = os.date("*t", now)
  local function at(day, h, m)
    return os.time { year = day.year, month = day.month, day = day.day, hour = h or 9, min = m or 0, sec = 0 }
  end
  if s == "now" then return now end
  local rel = s:match("^in%s+(.+)$") or s:match("^%+%s*(.+)$")
  if rel then
    local secs = zwei.time.parse((rel:gsub("%s+", "")))
    if secs then return now + secs end
  end
  local y, mo, d, rest = s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)[t%s]?(.*)$")
  if y then
    local h, m = clock(rest)
    if rest ~= "" and not h then error("can't read time " .. rest, 0) end
    return at({ year = tonumber(y), month = tonumber(mo), day = tonumber(d) }, h, m)
  end
  local word, tail = s:match("^(%a+)%s*(.*)$")
  local h, m = clock(tail or s)
  if word then
    local day
    if word == "today" or word == "tonight" then day = t
    elseif word == "tomorrow" then day = os.date("*t", now + 86400)
    elseif WEEK[word:sub(1, 3)] then
      local ahead = (WEEK[word:sub(1, 3)] - t.wday) % 7
      day = os.date("*t", now + (ahead == 0 and 7 or ahead) * 86400)
    end
    if day and (tail == "" or h) then
      if word == "tonight" and not h then h, m = 20, 0 end
      return at(day, h, m)
    end
  elseif h then
    return at(t, h, m)
  end
  error("can't read date " .. tostring(v), 0)
end

function util.iso(unix, time)
  if not unix then return nil end
  return os.date(time and "%Y-%m-%d %H:%M" or "%Y-%m-%d", unix)
end

function util.clock(unix) return unix and os.date("%H:%M", unix) or nil end

return setmetatable(M, {
  __index = function(_, k)
    local kit = M.get(k)
    if not kit then error("no kit named " .. tostring(k), 2) end
    return kit
  end,
})
