local N <const> = _zwei_native
local task <const> = zwei._task

local M = { kinds = {}, order = {}, flows = {}, tracing = false, busy = 0, results = {} }
local run_errors = {}

M.groups = {
  { "Triggers", "bolt" }, { "Input", "tray.and.arrow.down" }, { "Logic", "arrow.triangle.branch" },
  { "Lists", "list.bullet" }, { "Text", "textformat" }, { "Data", "curlybraces" }, { "Files", "folder" },
  { "Apps", "square.grid.2x2" }, { "System", "gearshape" }, { "Web", "globe" }, { "Output", "bell" },
}

local Flow = {}
local Node = {}
local Port = {}

local function port(node, name)
  local ports = rawget(node, "_ports")
  if not ports then
    ports = {}
    rawset(node, "_ports", ports)
  end
  local p = ports[name]
  if not p then
    p = setmetatable({ node = node, port = name }, Port)
    ports[name] = p
  end
  return p
end

Node.__index = function(n, k) return port(n, k) end

Flow.__index = function(f, k)
  if Flow[k] then return Flow[k] end
  return function(self, cfg)
    local node = setmetatable({ kind = k, cfg = cfg or {}, flow = self, index = #self.nodes + 1 }, Node)
    rawset(node, "edges", {})
    self.nodes[#self.nodes + 1] = node
    return node
  end
end

function M.new(meta)
  return setmetatable({ meta = meta or {}, nodes = {}, stops = {}, runs = {} }, Flow)
end

local function split(x)
  if getmetatable(x) == Port then return rawget(x, "node"), rawget(x, "port") end
  return x, "out"
end

function Flow:wire(...)
  local list = { ... }
  for i = 1, #list - 1 do
    local from, p = split(list[i])
    local to = split(list[i + 1])
    local edges = rawget(from, "edges")
    edges[#edges + 1] = { port = p, to = to }
  end
  return self
end

-- values

local function list(v)
  if type(v) == "table" then return v end
  if v == nil then return {} end
  return { v }
end

local function scalars(t)
  if #t == 0 and next(t) ~= nil then return false end
  for _, v in ipairs(t) do
    if type(v) == "table" then return false end
  end
  return true
end

local function show(v)
  if v == nil then return "" end
  if type(v) == "table" then
    if scalars(v) then
      local out = {}
      for i, x in ipairs(v) do out[i] = tostring(x) end
      return table.concat(out, " ")
    end
    return zwei.json.encode(v)
  end
  return tostring(v)
end

local function plain(v, depth)
  depth = depth or 0
  local t = type(v)
  if t == "table" and depth < 8 then
    local out = {}
    for k, x in pairs(v) do
      if type(k) == "string" or type(k) == "number" then out[k] = plain(x, depth + 1) end
    end
    return out
  end
  if t == "function" or t == "userdata" or t == "thread" or t == "table" then return tostring(v) end
  return v
end

local function fallback(v, default)
  if v == nil then return default end
  return v
end

local function decoded(text)
  local result, err = zwei.json.decode(text)
  if err then error(err, 0) end
  return result
end

local function truthy(v) return v ~= nil and v ~= false and v ~= "" and v ~= 0 end

-- templates: {input}, {input.path}, {var.name}, {count}, {clip}, {date}, {time}, {now}, a setting, |filters

local FILTERS <const> = {
  url = function(s) return zwei.url.encode(s) end, upper = string.upper, lower = string.lower,
  trim = function(s) return zwei.str.trim(s) end, title = function(s) return zwei.str.title(s) end,
  slug = function(s) return zwei.str.slug(s) end, base64 = function(s) return zwei.str.b64(s) end,
  html = function(s) return zwei.str.html(s) end, json = function(s) return zwei.json.encode(s) end,
  sh = function(s) return zwei.str.shell(s) end,
  q = function(s) return string.format("%q", s) end,
  len = function(s) return tostring(utf8.len(s) or #s) end,
}

local function lookup(k, input, ctx, cfg)
  if k == "input" then return input, true end
  local sub = k:match("^input%.(.+)$")
  if sub then return zwei.tbl.get(type(input) == "table" and input or {}, sub), true end
  if k == "count" then return type(input) == "table" and #input or (input ~= nil and 1 or 0), true end
  if k == "clip" then
    if ctx.clip == nil then ctx.clip = zwei.clip.safe_text() or "" end
    return ctx.clip, true
  end
  if k == "date" then return os.date("%Y-%m-%d"), true end
  if k == "time" then return os.date("%H:%M"), true end
  if k == "now" then return os.time(), true end
  if k == "flow" then return ctx.flow.meta.name or "", true end
  local var = k:match("^var%.(.+)$")
  if var then return zwei.tbl.get(ctx.vars, var), true end
  local v = cfg and cfg[k]
  if v ~= nil and type(v) ~= "table" and type(v) ~= "function" then return v, true end
  local head = k:match("^[^.]+")
  if ctx.vars[head] ~= nil then return zwei.tbl.get(ctx.vars, k), true end
  return nil, false
end

local function expand(s, input, ctx, cfg)
  if type(s) ~= "string" then return s end
  return (s:gsub("{([%w_.*-]+)([|%w_]*)}", function(k, filters)
    local v, known = lookup(k, input, ctx, cfg)
    if not known then return nil end
    local out = show(v)
    for f in filters:gmatch("[^|]+") do
      local fn = FILTERS[f]
      if fn then out = fn(type(v) == "table" and f == "json" and v or out) end
    end
    return out
  end))
end

local function value(s, input, ctx, cfg)
  if type(s) == "string" then
    local k = s:match("^{([%w_.*-]+)}$")
    if k then
      local v, known = lookup(k, input, ctx, cfg)
      if known then return v end
    end
  end
  return expand(s, input, ctx, cfg)
end

-- expressions: `input > 3`, `#input`, `num * 2`, `vars.x`, any variable by name, math functions

local exprs <const> = setmetatable({}, { __mode = "v" })

local function compile(src)
  local c = exprs[src]
  if c == nil then
    local fn, err = load("local _ENV = ...\nreturn " .. src, "=expression", "t")
    c = fn or err
    if fn then exprs[src] = fn end
  end
  if type(c) == "string" then error("can't read expression " .. src .. ": " .. c:gsub("^[^:]*:%d+: ", ""), 0) end
  return c
end

local function eval(src, input, ctx, extra)
  if type(src) == "function" then return src(input, ctx) end
  if type(src) ~= "string" then return src end
  local vars = ctx.vars
  local env = setmetatable({ input = input, num = tonumber(input), vars = vars, ctx = ctx }, {
    __index = function(_, k)
      if extra and extra[k] ~= nil then return extra[k] end
      local v = vars[k]
      if v ~= nil then return v end
      v = math[k]
      if v ~= nil then return v end
      return _G[k]
    end,
  })
  return compile(src)(env)
end

local function tester(t, ctx)
  if type(t) == "function" then return function(x) return truthy(t(x, ctx)) end end
  if t == nil or t == "" then return truthy end
  if type(t) == "string" then return function(x) return truthy(eval(t, x, ctx)) end end
  return function(x) return x == t end
end

local failure <const> = {}
local function message(err)
  if type(err) == "table" then
    err = rawget(err, "msg") or rawget(err, "message") or rawget(err, "reason") or "Workflow step failed"
  end
  local ok, s = pcall(tostring, err)
  if ok then
    s = s:match("^[^\n]*"):gsub("^[^:\n]*:%d+: ", "")
    if s:find("%S") then return s end
  end
  return "Workflow step failed"
end

-- running

local privacy <const> = setmetatable({}, { __mode = "k" })

local function preview(v, depth)
  if type(v) == "string" and #v > 800 then return ("%d bytes"):format(#v) end
  if type(v) ~= "table" then return v end
  if depth == 0 then return "…" end
  local out, n = {}, 0
  for key, value in pairs(v) do
    if n == 10 then out["…"] = "…" break end
    out[preview(key, 0)] = preview(value, depth - 1)
    n = n + 1
  end
  return out
end

local tracing
local function trace(f, node, state, v, run, port)
  local job = run and run.job
  local events = job and job.events
  if events and rawget(f, "path") ~= job.path then events = nil end
  if events and #events >= 4096 then job.truncated, events = true, nil end
  local live = M.tracing
  if live and tracing and tracing.path then
    if tracing.flow ~= f then
      tracing.flow = f
      tracing.matches = tracing.path == rawget(f, "path") and tracing.source == rawget(f, "source")
    end
    live = tracing.matches
  end
  if not live and not events then return end
  if run and run.private then v = nil end
  local shown = preview(v, 2)
  if type(v) == "table" then shown = zwei.inspect(shown, 2) elseif v ~= nil then shown = tostring(shown) end
  local e = { flow = rawget(f, "path"), node = rawget(node, "index"), state = state,
              kind = rawget(node, "kind"), count = #f.nodes, run = run and run.id, port = port,
              value = shown and zwei.str.truncate(shown, 200) or nil }
  if live then N.host("flow.trace", e) end
  if events then events[#events + 1] = e end
end

local function targets(node, p)
  local out = {}
  for _, e in ipairs(rawget(node, "edges")) do
    if e.port == p then out[#out + 1] = e.to end
  end
  return out
end

local walk

local function fan(f, nodes, v, vars)
  if #nodes == 0 then return v end
  if #nodes == 1 then return walk(f, nodes[1], v, vars) end
  local ts = {}
  for i, n in ipairs(nodes) do ts[i] = task.child(function() return pcall(walk, f, n, v, vars) end) end
  local last, err
  for _, t in ipairs(ts) do
    local ok, r = t:join()
    if not ok then err = err or r elseif r ~= nil then last = r end
  end
  if err then error(err, 0) end
  return last
end

local Ctx = {}
Ctx.__index = Ctx

function Ctx:follow(p, v) return fan(self.flow, targets(self.node, p), v, self.vars) end
function Ctx:has(p) return #targets(self.node, p) > 0 end
function Ctx:eval(src, input) return eval(src, fallback(input, self.input), self) end
function Ctx:test(t) return tester(t, self) end

local function context(f, node, input, vars)
  local cfg = rawget(node, "cfg")
  local ctx = setmetatable({ vars = vars, flow = f, node = node, input = input, cfg = cfg }, Ctx)
  ctx.text = function(v, x) return expand(v, fallback(x, input), ctx, cfg) end
  ctx.value = function(v, x) return value(v, fallback(x, input), ctx, cfg) end
  -- Known placeholders in `s` and their expanded text, for blocks that pass values instead of splicing them in.
  ctx.fill = function(s)
    local out = {}
    for whole, k in tostring(s or ""):gmatch("({([%w_.*-]+)[|%w_]*})") do
      if select(2, lookup(k, input, ctx, cfg)) then out[whole] = expand(whole, input, ctx, cfg) end
    end
    return out
  end
  return ctx
end

local interactive <const> = { selection = true, choosefile = true, paste = true }

local function step(f, node, input, vars)
  local kind = rawget(node, "kind")
  local k = M.kinds[kind]
  if not k then error({ msg = "unknown block " .. tostring(kind) }, 0) end
  if not k.run then return nil end
  local cfg = rawget(node, "cfg")
  local run = privacy[vars]
  if run.turn ~= task.resumes then run.turn, run.steps = task.resumes, 0 end
  run.steps = run.steps + 1
  if run.steps > math.max(10000, #f.nodes * 2) then
    error({ msg = "Workflow ran too many blocks without waiting. Check its wires or add a Wait block." }, 0)
  end
  local action = kind == "action" and zwei.kit._action(cfg[1])
  if kind == "secret" or (kind == "ask" and cfg.secret) or (action and action.secret) then run.private = true end
  local ctx = context(f, node, input, vars)
  trace(f, node, "run", input, run)
  local fn = k.run
  if zwei.headless and interactive[kind] then fn = function() error("Open Zwei to use " .. k.title, 0) end end
  local ok, out, p = xpcall(fn, function(e)
    if getmetatable(e) == failure then return e end
    local msg = message(e)
    return setmetatable({ msg = msg, trace = debug.traceback(msg, 2), node = rawget(node, "index") }, failure)
  end, input, cfg, ctx)
  if not ok then
    trace(f, node, "error", out.msg, run, "err")
    if #targets(node, "err") > 0 then
      vars.error = out.msg
      return out.msg, "err"
    end
    error(out, 0)
  end
  trace(f, node, "done", out, run, p or (p == nil and out ~= nil and "out" or nil))
  return out, p
end

walk = function(f, node, input, vars)
  while true do
    local out, p = step(f, node, input, vars)
    if p == false then return out end
    if out == nil and p == nil then return nil end
    local next = targets(node, p or "out")
    if #next == 0 then return out end
    if #next > 1 then return fan(f, next, out, vars) end
    node, input = next[1], out
  end
end

local function report(f, err)
  local msg = getmetatable(err) == failure and ((err.trace or err.msg) .. (err.node and ("\nblock " .. err.node) or "")) or message(err)
  N.report("flow " .. (f.meta.name or "?"), tostring(msg))
end

local function launch(f, job, fn)
  if job then job.pending = job.pending + 1 end
  M.busy = M.busy + 1
  local runs = f.runs
  local t <const> = task.go(fn)
  if job then job.tasks[t] = true end
  local function done()
    M.busy = M.busy - 1
    runs[t] = nil
    if job then
      job.pending = job.pending - 1
      job.tasks[t] = nil
      if t.cancelled then job.error = "Workflow cancelled"
      elseif t.err and not job.error then job.error = "Workflow could not finish" end
    end
  end
  if t:done() then done() else runs[t], t.on_done = true, done end
end

function Flow:_emit(node, v, p, job)
  launch(self, job, function()
    local vars, run = {}, { job = job }
    privacy[vars] = run
    if M.tracing or (job and job.events) then run.id = job and job.id or zwei.str.uuid() end
    trace(self, node, "done", v, run, p or "out")
    local ok, r = pcall(fan, self, targets(node, p or "out"), v, vars)
    if run.private then r = not ok and "A private workflow step failed" or nil end
    local path = rawget(self, "path") or ""
    if ok then
      if job then job.result = r else M.results[path] = r end
    else
      local msg = message(r)
      if job then job.error = msg else run_errors[path] = msg end
      report(self, r)
      zwei.toast((self.meta.name or "Workflow") .. ": " .. msg, { kind = "error" })
    end
  end)
end

function Flow:_start(strict, defer_emits)
  local activation = { pending = defer_emits and {} or nil }
  self.activation = activation
  for _, node in ipairs(self.nodes) do
    local k = M.kinds[rawget(node, "kind")]
    if k and k.start then
      local live = true
      local function fire(v, p)
        if not live or rawget(self, "activation") ~= activation then return end
        self:_emit(node, v, p)
      end
      local ok, stop = pcall(k.start, rawget(node, "cfg"), function(v, p)
        if not live or rawget(self, "activation") ~= activation then return end
        local pending = activation.pending
        if pending then pending[#pending + 1] = { fire, v, p } else fire(v, p) end
      end, self, node)
      if ok and stop then self.stops[#self.stops + 1] = stop end
      if not ok then
        live = false
        if strict then return nil, message(stop) or tostring(stop) end
        N.report("flow " .. (self.meta.name or "?"), message(stop) or tostring(stop))
      end
    end
  end
  return self
end

function Flow:_release_emits(replay)
  local activation = rawget(self, "activation")
  local pending = activation and activation.pending
  if not pending then return end
  activation.pending = nil
  if replay then
    for _, event in ipairs(pending) do event[1](event[2], event[3]) end
  end
end

function Flow:_unregister()
  self:_release_emits(false)
  self.activation = nil
  for _, s in ipairs(self.stops) do pcall(s) end
  self.stops = {}
end

function Flow:_stop()
  self:_unregister()
  for t in pairs(self.runs) do t:cancel() end
  for _, node in ipairs(self.nodes) do
    local k = M.kinds[rawget(node, "kind")]
    if k and k.cleanup then pcall(k.cleanup, node) end
  end
end

local function entries(f)
  local starts, all = {}, {}
  for _, node in ipairs(f.nodes) do
    local k = M.kinds[rawget(node, "kind")]
    if k and k.trigger then
      all[#all + 1] = node
      if rawget(node, "kind") == "start" then starts[#starts + 1] = node end
    end
  end
  return #starts > 0 and starts or all
end

-- A manual run starts at the Start blocks, else at every trigger.
function Flow:_run(v, job)
  local starts = entries(self)
  if #starts == 0 then error("Add a trigger before running this workflow", 0) end
  for _, node in ipairs(starts) do self:_emit(node, v, nil, job) end
end

local depths <const> = setmetatable({}, { __mode = "k" })

---Run the flow to completion in the current task and return its result.
function Flow:_call(v, vars, entry)
  vars = vars or {}
  if (depths[vars] or 0) > 16 then error({ msg = "workflows call each other too deeply" }, 0) end
  privacy[vars] = privacy[vars] or {}
  local last
  for _, node in ipairs(entry and {entry} or entries(self)) do
    local x = fan(self, targets(node, "out"), v, vars)
    if x ~= nil then last = x end
  end
  return last
end

-- catalogue

local G <const> = {}
for i, g in ipairs(M.groups) do G[g[1]] = i end

function M.kind(name, spec)
  spec.kind = name
  spec.group = spec.group or "Logic"
  if not M.kinds[name] then M.order[#M.order + 1] = name end
  M.kinds[name] = spec
  M.catalog = nil
end

local K = M.kind

local function pass(fn)
  return function(input, cfg, ctx)
    fn(input, cfg, ctx)
    return input, "out"
  end
end

local function paths(v)
  local out = {}
  for _, p in ipairs(list(v)) do out[#out + 1] = zwei.path.expand(tostring(p)) end
  return out
end

local function one(v)
  if type(v) == "table" then return v[1] end
  return v
end

local function toggle(mode, fn)
  local function request(on)
    local v, err = fn(on)
    if v == nil then error(err or "Could not read the system setting", 0) end
    return v
  end
  if mode == "on" or mode == "off" then return request(mode == "on") end
  if mode == "status" then return request() end
  if mode ~= "toggle" then error("Choose on, off, toggle or status", 0) end
  local current = request()
  if type(current) == "table" then current = current.on end
  if type(current) ~= "boolean" then error("Could not read the system setting", 0) end
  return request(not current)
end

local ONOFF <const> = { "toggle", "on", "off", "status" }

-- Triggers

K("start", { title = "Run Manually", icon = "play", group = "Triggers", trigger = true, keywords = "manual button test",
  summary = "Starts when you press Run", fields = {} })
K("hotkey", { title = "Hotkey", icon = "keyboard", group = "Triggers", trigger = true, keywords = "shortcut key chord",
  summary = "Starts on a keyboard shortcut, globally or in one app",
  fields = { { "chord", "", type = "hotkey" },
             { "app", "", key = "app", type = "app", hint = "any app", suggest = "apps" },
             { "except", false, key = "except", title = "Except this app" },
             { "input", "none", key = "input", choices = { "none", "app name", "bundle id" } } },
  start = function(...) return require("zwei.flow.hotkey")(...) end })
K("command", { title = "Command", icon = "command", group = "Triggers", trigger = true,
  keywords = "launcher search keyword", summary = "Run by name or alias. Type text after it, or press Right Arrow to enter input.",
  fields = { { "title", "", type = "string" }, { "icon", "", key = "icon", type = "symbol" },
             { "alias", "", key = "alias", type = "string" } },
  start = require("zwei.flow.commands").start })
local function interval(cfg)
  local n = zwei.time.parse(cfg.every or cfg[1] or "1h")
  assert(n and n > 0 and n < math.huge, "Use a positive interval such as 5m")
  return n
end

K("schedule", { title = "Every", icon = "clock", group = "Triggers", trigger = true,
  keywords = "schedule interval repeat timer cron", summary = "Starts again and again on an interval",
  fields = { { "every", "1h", key = "every", type = "duration" } },
  start = function(cfg, emit)
    local t = zwei.timer.every(interval(cfg), function() emit(os.time()) end)
    return function() t:stop() end
  end })

local DAYS <const> = { every = { 1, 2, 3, 4, 5, 6, 7 }, weekdays = { 2, 3, 4, 5, 6 }, weekends = { 1, 7 } }

local function next_at(cfg)
  local h, m = tostring(cfg[1] or "09:00"):match("^(%d%d?):(%d%d)$")
  h, m = tonumber(h), tonumber(m)
  assert(h and h < 24 and m < 60, "Use a time from 00:00 to 23:59")
  local days = assert(DAYS[cfg.days or "every"], "Choose every day, weekdays or weekends")
  local now = os.time()
  local t = os.date("*t", now)
  for add = 0, 7 do
    local at = os.time { year = t.year, month = t.month, day = t.day + add, hour = h, min = m, sec = 0 }
    if at > now and zwei.tbl.index(days, os.date("*t", at).wday) then return at end
  end
  error("No matching date", 0)
end

K("at", { title = "Time of Day", icon = "alarm", group = "Triggers", trigger = true,
  keywords = "schedule daily morning clock alarm weekday", summary = "Starts at a time every day",
  fields = { { "time", "09:00", hint = "HH:MM" }, { "days", "every", key = "days", choices = { "every", "weekdays", "weekends" } } },
  start = function(cfg, emit)
    local t
    local function arm()
      t = zwei.timer.at(next_at(cfg), function()
        arm()
        emit(os.time())
      end)
    end
    arm()
    return function() t:stop() end
  end })
K("event", { title = "Event", icon = "bolt", group = "Triggers", trigger = true, keywords = "system notification signal",
  summary = "Starts when Zwei or macOS sends an event",
  fields = { { "event", "sys.wake", suggest = "events" } },
  presets = {
    { title = "Wake from Sleep", icon = "sun.max", args = { "sys.wake" }, keywords = "wake resume" },
    { title = "Going to Sleep", icon = "moon.zzz", args = { "sys.sleep" }, keywords = "sleep" },
    { title = "Screen Locked", icon = "lock", args = { "sys.lock" }, keywords = "lock" },
    { title = "Screen Unlocked", icon = "lock.open", args = { "sys.unlock" }, keywords = "unlock login" },
    { title = "Appearance Changed", icon = "circle.lefthalf.filled", args = { "sys.dark" }, keywords = "dark light mode" },
    { title = "Display Changed", icon = "display.2", args = { "screen.change" }, keywords = "monitor screen" },
    { title = "Space Changed", icon = "square.split.2x1", args = { "space.change" }, keywords = "desktop mission control" },
  },
  start = function(cfg, emit) return zwei.on(cfg[1], function(v) emit(v) end) end })
K("appevent", { title = "App Event", icon = "app.badge", group = "Triggers", trigger = true,
  keywords = "application launched quit activated focus switch", summary = "Starts when an app launches, quits or comes to the front",
  fields = { { "when", "launch", choices = { "launch", "quit", "focus" } }, { "app", "", key = "app", type = "app", hint = "any app", suggest = "apps" } },
  start = function(cfg, emit)
    local want = (cfg.app or ""):lower()
    return zwei.on("app." .. (cfg[1] or "launch"), function(a)
      a = a or {}
      if want == "" or (a.name or ""):lower() == want or a.id == cfg.app then emit(a.name) end
    end)
  end })
K("copied", { title = "Clipboard Changed", icon = "doc.on.clipboard", group = "Triggers", trigger = true,
  keywords = "copy pasteboard", summary = "Starts with the text whenever you copy", fields = {},
  start = function(_, emit) return zwei.on("clip.change", function(e) emit(e and e.text) end) end })
K("watch", { title = "Folder Changed", icon = "folder.badge.gearshape", group = "Triggers", trigger = true,
  keywords = "files added downloads monitor", summary = "Starts with the changed paths in a folder",
  fields = { { "path", "~/Downloads", type = "folder" } },
  start = function(cfg, emit)
    local w = zwei.fs.watch(cfg[1], function(p) emit(p) end)
    return function() w:stop() end
  end })
K("link", { title = "Link", icon = "link", group = "Triggers", trigger = true, keywords = "url scheme zwei:// deep link",
  summary = "Starts from a zwei://route?input=… link", fields = { { "route", "my-flow" } },
  start = function(cfg, emit) return zwei.url.handle(cfg[1], function(q) emit(q.input or q.q) end) end })

-- Input

K("selection", { title = "Selection", icon = "selection.pin.in.out", group = "Input", keywords = "selected text finder files",
  summary = "The selected text, files or URL in the front app",
  ports = { "out", "no" }, labels = { out = "selection", no = "empty" },
  run = function(_, _, ctx)
    local p = zwei.selection()
    if p then
      if p.files and #p.files > 0 then return p.files end
      if p.text and p.text ~= "" then return p.text end
      if p.url and p.url ~= "" then return p.url end
    end
    if ctx:has("no") then return nil, "no" end
  end })
K("clipboard", { title = "Clipboard", icon = "doc.on.clipboard", group = "Input", keywords = "paste pasteboard image files",
  summary = "What's on the clipboard: text, HTML, URL, files or an image path",
  fields = { { "as", "text", key = "as", choices = { "text", "html", "url", "files", "image" } } },
  presets = { { title = "Clipboard Image", icon = "photo.on.rectangle", args = { { key = "as", value = "image" } }, keywords = "picture png" },
              { title = "Clipboard Files", icon = "doc.on.doc", args = { { key = "as", value = "files" } }, keywords = "finder" } },
  run = function(_, cfg, ctx)
    local kind = cfg.as or "text"
    local v = zwei.clip.get(kind)
    if v and (zwei.clip.protected() or (kind ~= "image" and kind ~= "files" and not zwei.clip.safe_text())) then
      privacy[ctx.vars].private = true
    end
    return v
  end })
K("cliphistory", { title = "Clipboard History", icon = "clock.arrow.circlepath", group = "Input",
  keywords = "recent copies pasteboard", summary = "Recently copied texts, newest first",
  fields = { { "limit", 10, type = "number" } },
  run = function(_, cfg)
    local out = {}
    for _, e in ipairs(zwei.store("clipboard").items or {}) do
      if #out >= (tonumber(cfg[1]) or 10) then break end
      out[#out + 1] = e.text
    end
    return out
  end })
K("ask", { title = "Ask", icon = "questionmark.bubble", group = "Input", keywords = "prompt input text question",
  summary = "Asks for a line of text",
  fields = { { "prompt", "Text" }, { "default", "", key = "default" }, { "secret", false, key = "secret" } },
  run = function(_, cfg, ctx)
    return zwei.ask(ctx.text(cfg[1] or "Text"), { default = cfg.default and ctx.text(cfg.default), secret = cfg.secret })
  end })
K("pick", { title = "Choose from List", icon = "list.bullet", group = "Input", keywords = "pick select menu options multiple",
  summary = "Lets you choose one item, or several with Multi",
  fields = { { "title", "Choose" }, { "items", {}, key = "items", type = "list", hint = "uses the input when empty" },
             { "multi", false, key = "multi" } },
  run = function(input, cfg, ctx)
    local items, src = {}, (cfg.items and #cfg.items > 0) and cfg.items or list(input)
    for i, v in ipairs(src) do
      items[i] = { title = type(v) == "table" and (v.title or v.name or zwei.json.encode(v)) or ctx.text(tostring(v)), value = v }
    end
    if cfg.multi then
      local chosen = zwei.pick(items, { title = ctx.text(cfg[1] or "Choose"), multi = true })
      if not chosen or #chosen == 0 then return nil end
      return zwei.tbl.map(chosen, function(it) return it.value end)
    end
    local it = zwei.pick(items, { title = ctx.text(cfg[1] or "Choose") })
    return it and it.value
  end })
K("confirm", { title = "Confirm", icon = "checkmark.circle", group = "Input", ports = { "out", "no" },
  labels = { out = "yes", no = "no" }, keywords = "yes no question dialog", summary = "Asks yes or no",
  fields = { { "text", "Continue?" } },
  run = function(input, cfg, ctx)
    if zwei.confirm(ctx.text(cfg[1] or "Continue?")) then return input, "out" end
    return input, "no"
  end })
K("form", { title = "Form", icon = "list.bullet.rectangle", group = "Input", keywords = "dialog fields several inputs",
  summary = "Asks for several values at once; outputs a table keyed by label. Write `Label: a, b` for choices, `Label: bool`",
  fields = { { "title", "Details" }, { "fields", { "Name", "Notes" }, key = "fields", type = "list" } },
  run = function(_, cfg, ctx)
    local fields = {}
    for i, f in ipairs(cfg.fields or {}) do
      if type(f) == "table" then fields[i] = f else
        local label, rest = tostring(f):match("^([^:]+):%s*(.*)$")
        if label and rest:find(",") then
          fields[i] = { label, choices = zwei.str.split(rest, "%s*,%s*", false) }
        elseif label and (rest == "bool" or rest == "number") then
          fields[i] = { label, type = rest }
        else
          fields[i] = { label or tostring(f), rest }
        end
      end
    end
    return zwei.form(fields, { title = ctx.text(cfg[1] or "Details") })
  end })
K("designer_form", { title = "Designed Form", icon = "list.bullet.rectangle", group = "Input", ports = { "out", "no" },
  labels = { out = "submit", no = "cancel" }, keywords = "form designer stage panel layout inputs",
  summary = "Opens the workflow’s designed form and returns its bound values",
  run = function(input, cfg, ctx)
    local values = zwei.designer._run(cfg.design, rawget(ctx.flow, "source"))
    if values then return values end
    return input, "no"
  end })
K("choosefile", { title = "Choose File", icon = "doc.badge.plus", group = "Input", keywords = "open panel pick folder browse",
  summary = "Asks for a file or folder in the open panel",
  fields = { { "prompt", "" }, { "folder", false, key = "folder" }, { "multiple", false, key = "multiple" },
             { "types", {}, key = "types", type = "list", hint = "extensions, e.g. png" } },
  presets = { { title = "Choose Folder", icon = "folder.badge.plus", group = "Files", args = { "", { key = "folder", value = true } } } },
  run = function(_, cfg, ctx)
    return zwei.fs.choose { prompt = (cfg[1] or "") ~= "" and ctx.text(cfg[1]) or nil, folder = cfg.folder,
                            multiple = cfg.multiple, types = cfg.types }
  end })

-- Logic

K("when", { title = "If", icon = "arrow.triangle.branch", group = "Logic", ports = { "out", "no" },
  labels = { out = "then", no = "else" }, keywords = "condition test check compare if then else",
  summary = "Continues on then or else. The test is a Lua expression using input",
  fields = { { "test", "input ~= nil", type = "expr" } },
  run = function(input, cfg, ctx) return input, ctx:test(cfg[1])(input) and "out" or "no" end })
K("branch", { title = "If / Else If", icon = "arrow.triangle.branch", group = "Logic", ports = { "no" }, dynamic = "cases",
  labels = { no = "else" }, keywords = "condition multiple elseif cases route",
  summary = "Tries each test in order and continues on the first that passes",
  fields = { { "cases", { { "big", "num and num > 100" }, { "small", "num and num < 10" } }, key = "cases", type = "cases" } },
  run = function(input, cfg, ctx)
    for _, c in ipairs(cfg.cases or {}) do
      if ctx:test(c[2])(input) then return input, c[1] end
    end
    return input, "no"
  end })
K("switch", { title = "Switch", icon = "switch.2", group = "Logic", ports = { "no" }, dynamic = "cases",
  labels = { no = "default" }, keywords = "case match value route equals",
  summary = "Continues on the output named like the value",
  fields = { { "cases", { "red", "green", "blue" }, key = "cases", type = "list" },
             { "on", "", key = "on", type = "expr", hint = "input" } },
  run = function(input, cfg, ctx)
    local v = input
    if cfg.on and cfg.on ~= "" then v = ctx:eval(cfg.on) end
    v = tostring(v)
    for _, c in ipairs(cfg.cases or {}) do
      if tostring(c) == v then return input, tostring(c) end
    end
    return input, "no"
  end })
local function yield_round(i)
  if i % 256 == 0 and task.current() then task.wait(0) end
end

K("each", { title = "For Each", icon = "arrow.triangle.2.circlepath", group = "Logic", ports = { "out", "done" },
  labels = { out = "each", done = "done" }, keywords = "loop iterate every item list map",
  summary = "Runs the each branch once per item; done gets the list of results",
  fields = { { "parallel", false, key = "parallel" } },
  run = function(input, cfg, ctx)
    local items, out = list(input), {}
    if cfg.parallel then
      local next = targets(ctx.node, "out")
      for start = 1, #items, 16 do
        local ts = {}
        for i = start, math.min(start + 15, #items) do
          yield_round(i)
          local vars = setmetatable({ index = i }, { __index = ctx.vars, __newindex = ctx.vars })
          privacy[vars], depths[vars] = privacy[ctx.vars], depths[ctx.vars]
          ts[#ts + 1] = task.child(function() return pcall(fan, ctx.flow, next, items[i], vars) end)
        end
        for _, t in ipairs(ts) do
          local ok, r = t:join()
          if not ok then
            for _, other in ipairs(ts) do other:cancel() end
            error(r, 0)
          end
          if r ~= nil then out[#out + 1] = r end
        end
      end
    else
      for i, v in ipairs(items) do
        yield_round(i)
        ctx.vars.index = i
        local r = ctx:follow("out", v)
        if r ~= nil then out[#out + 1] = r end
      end
    end
    return out, "done"
  end })
K("times", { title = "Repeat", icon = "repeat", group = "Logic", ports = { "out", "done" },
  labels = { out = "body", done = "done" }, keywords = "loop n times count",
  summary = "Runs the body a number of times, passing each result to the next round",
  fields = { { "count", 3, type = "number" } },
  run = function(input, cfg, ctx)
    local v = input
    local count = math.floor(tonumber(ctx.value(cfg[1])) or 3)
    if count == math.huge then error("Repeat needs a finite count", 0) end
    for i = 1, count do
      yield_round(i)
      ctx.vars.index = i
      local r = ctx:follow("out", v)
      if r ~= nil then v = r end
    end
    return v, "done"
  end })
K("loop", { title = "While", icon = "arrow.clockwise", group = "Logic", ports = { "out", "done" },
  labels = { out = "body", done = "done" }, keywords = "loop until condition repeat",
  summary = "Runs the body while the test passes, feeding each result back in; stops at max rounds",
  fields = { { "test", "num and num < 10", type = "expr" }, { "max", 1000, key = "max", type = "number" } },
  run = function(input, cfg, ctx)
    local test, v, n, cap = ctx:test(cfg[1]), input, 0, tonumber(cfg.max) or 1000
    while test(v) do
      n = n + 1
      yield_round(n)
      if n > cap then error("While stopped after " .. cap .. " rounds", 0) end
      ctx.vars.index = n
      local r = ctx:follow("out", v)
      if r == nil then break end
      v = r
    end
    return v, "done"
  end })
K("try", { title = "Try", icon = "shield.lefthalf.filled", group = "Logic", ports = { "out", "err" },
  labels = { out = "try", err = "catch" }, keywords = "error catch handle fail recover",
  summary = "Runs the try branch; if anything in it fails, catch gets the error message", fields = {},
  run = function(input, _, ctx)
    local ok, r = pcall(ctx.follow, ctx, "out", input)
    if ok then return r, false end
    ctx.vars.error = message(r)
    return message(r), "err"
  end })
K("all", { title = "Run in Parallel", icon = "arrow.triangle.branch", group = "Logic", ports = { "out", "done" },
  labels = { out = "branches", done = "all done" }, keywords = "concurrent together wait all join",
  summary = "Runs every branch at once; done gets the list of their results", fields = {},
  run = function(input, _, ctx)
    local ts, out = {}, {}
    for i, n in ipairs(targets(ctx.node, "out")) do
      ts[i] = task.child(function() return pcall(walk, ctx.flow, n, input, ctx.vars) end)
    end
    for _, t in ipairs(ts) do
      local ok, r = t:join()
      if not ok then error(r, 0) end
      if r ~= nil then out[#out + 1] = r end
    end
    return out, "done"
  end })
K("race", { title = "First to Finish", icon = "flag.checkered", group = "Logic", ports = { "out", "done" },
  labels = { out = "branches", done = "first" }, keywords = "race fastest timeout any",
  summary = "Runs every branch at once and continues with the first result", fields = {},
  run = function(input, _, ctx)
    local ts = {}
    for i, n in ipairs(targets(ctx.node, "out")) do
      ts[i] = task.child(function() return pcall(walk, ctx.flow, n, input, ctx.vars) end)
    end
    if #ts == 0 then return input, "done" end
    local won = task.suspend(function(done)
      for i, t in ipairs(ts) do
        if t:done() then return done(i) end
        t.waiters[#t.waiters + 1] = function() done(i) end
      end
    end)
    for i, t in ipairs(ts) do if i ~= won then t:cancel() end end
    local ok, r = ts[won]:join()
    if not ok then error(r, 0) end
    return r, "done"
  end })
K("delay", { title = "Wait", icon = "hourglass", group = "Logic", keywords = "sleep pause delay seconds",
  summary = "Waits, then continues", fields = { { "seconds", 1, type = "duration" } },
  run = function(input, cfg)
    zwei.wait(zwei.time.parse(cfg[1]) or 1)
    return input, "out"
  end })
K("debounce", { title = "Debounce", icon = "timer", group = "Logic", keywords = "quiet settle latest burst",
  summary = "Lets only the latest of a burst through, once things are quiet",
  fields = { { "quiet", "1s", type = "duration" } },
  run = function(input, cfg, ctx)
    local n = ctx.node
    local gen = (rawget(n, "_gen") or 0) + 1
    rawset(n, "_gen", gen)
    zwei.wait(zwei.time.parse(cfg[1]) or 1)
    if rawget(n, "_gen") ~= gen then return nil end
    return input, "out"
  end })
K("throttle", { title = "Throttle", icon = "speedometer", group = "Logic", keywords = "rate limit at most once",
  summary = "Lets one through, then drops the rest for a while",
  fields = { { "every", "1s", type = "duration" } },
  run = function(input, cfg, ctx)
    local n, now = ctx.node, N.now()
    local last = rawget(n, "_last")
    if last and now - last < (zwei.time.parse(cfg[1]) or 1) then return nil end
    rawset(n, "_last", now)
    return input, "out"
  end })
K("set", { title = "Set Variable", icon = "character.textbox", group = "Logic", keywords = "variable store remember assign",
  summary = "Remembers a value for later blocks as {var.name}",
  fields = { { "name", "value" }, { "value", "{input}", key = "value" } },
  run = function(input, cfg, ctx)
    ctx.vars[cfg[1] or "value"] = ctx.value(fallback(cfg.value, "{input}"))
    return input, "out"
  end })
K("get", { title = "Get Variable", icon = "character.cursor.ibeam", group = "Logic", keywords = "variable read recall",
  summary = "Continues with a variable's value",
  fields = { { "name", "value" }, { "default", "", key = "default" } },
  run = function(_, cfg, ctx)
    local v = zwei.tbl.get(ctx.vars, cfg[1] or "value")
    if v == nil then return ctx.value(cfg.default or "") end
    return v
  end })
K("push", { title = "Append to Variable", icon = "text.append", group = "Logic", keywords = "variable list add collect accumulate",
  summary = "Adds the input to a list variable",
  fields = { { "name", "items" }, { "value", "{input}", key = "value" } },
  run = function(input, cfg, ctx)
    local key = cfg[1] or "items"
    local t = ctx.vars[key]
    if type(t) ~= "table" then
      t = {}
      ctx.vars[key] = t
    end
    t[#t + 1] = ctx.value(fallback(cfg.value, "{input}"))
    return input, "out"
  end })

local function flowpath(name)
  local p = zwei.path.expand(name)
  if not p:find("/") then p = M.dir() .. "/" .. p end
  if not p:find("%.lua$") then p = p .. ".lua" end
  return p
end

local fresh

local function nested(ctx)
  local vars = {}
  privacy[vars] = privacy[ctx.vars]
  depths[vars] = (depths[ctx.vars] or 0) + 1
  return vars
end

K("call", { title = "Run Workflow", icon = "point.3.connected.trianglepath.dotted", group = "Logic",
  keywords = "subflow call function reuse another workflow", summary = "Runs another workflow with this input and continues with its result",
  fields = { { "workflow", "", suggest = "flows" }, { "args", {}, key = "args", type = "map", hint = "variables for it" } },
  run = function(input, cfg, ctx)
    local p = flowpath(ctx.text(cfg[1]))
    local g = fresh(p)
    local vars = nested(ctx)
    for k, v in pairs(cfg.args or {}) do vars[k] = ctx.value(v) end
    return g:_call(input, vars)
  end })
K("stop", { title = "Return", icon = "return", group = "Logic", keywords = "stop end exit result done halt",
  summary = "Ends this path; its value becomes the result",
  fields = { { "value", "{input}" } },
  run = function(_, cfg, ctx) return ctx.value(cfg[1] or "{input}"), false end })
K("lua", { title = "Lua", icon = "chevron.left.forwardslash.chevron.right", group = "Logic", keywords = "code script function custom",
  summary = "Runs a Lua function with the input",
  fields = { { "run", "function(input, ctx)\n  return input\nend", type = "code" } },
  run = function(input, cfg, ctx) return (cfg[1](input, ctx)) end })
K("note", { title = "Note", icon = "note.text", group = "Logic", passive = true, keywords = "comment annotation docs sticky",
  summary = "A note on the canvas; does nothing", fields = { { "text", "Note", type = "text" } } })
K("frame", { title = "Group", icon = "rectangle.dashed", group = "Logic", passive = true, keywords = "frame box section region",
  summary = "A labelled frame behind blocks",
  fields = { { "title", "Group" }, { "w", 600, key = "w", type = "number" }, { "h", 300, key = "h", type = "number" } } })

-- Lists

K("list", { title = "List", icon = "list.bullet", group = "Lists", keywords = "array items literal values",
  summary = "A fixed list of values", fields = { { "items", { "one", "two", "three" }, key = "items", type = "list" } },
  run = function(_, cfg, ctx)
    local out = {}
    for i, v in ipairs(cfg.items or {}) do out[i] = ctx.value(v) end
    return out
  end })
K("range", { title = "Range", icon = "number", group = "Lists", keywords = "numbers sequence count from to step",
  summary = "Numbers from one value to another",
  fields = { { "from", 1, type = "number" }, { "to", 10, type = "number" }, { "step", 1, key = "step", type = "number" } },
  run = function(_, cfg, ctx)
    return zwei.tbl.range(tonumber(ctx.value(cfg[1])) or 1, tonumber(ctx.value(cfg[2])) or 10, tonumber(ctx.value(cfg.step)))
  end })
K("len", { title = "Length", icon = "ruler", group = "Lists", keywords = "count size characters items how many",
  summary = "Number of items in a list, or characters in text",
  presets = { { title = "Text Length", icon = "character.cursor.ibeam", group = "Text", args = {}, keywords = "characters" } },
  run = function(input)
    if type(input) == "table" then return #input end
    if input == nil then return 0 end
    return zwei.str.len(tostring(input))
  end })
K("nth", { title = "Item at Index", icon = "number.square", group = "Lists", keywords = "element position index get",
  summary = "One item by position; negative counts from the end", fields = { { "index", 1, type = "number" } },
  presets = { { title = "First Item", icon = "arrow.up.to.line", args = { 1 }, keywords = "head" },
              { title = "Last Item", icon = "arrow.down.to.line", args = { -1 }, keywords = "tail end" } },
  run = function(input, cfg)
    local t, i = list(input), math.floor(tonumber(cfg[1]) or 1)
    if i < 0 then i = #t + i + 1 end
    return t[i]
  end })
K("slice", { title = "Slice", icon = "scissors", group = "Lists", keywords = "sublist range take skip first n substring",
  summary = "Items (or characters) from one position to another; negative counts from the end",
  fields = { { "from", 1, type = "number" }, { "to", -1, type = "number" } },
  run = function(input, cfg)
    local a, b = math.floor(tonumber(cfg[1]) or 1), math.floor(tonumber(cfg[2]) or -1)
    local text = type(input) == "string"
    local t = text and input or list(input)
    local n = text and utf8.len(t) or #t
    if a < 0 then a = n + a + 1 end
    if b < 0 then b = n + b + 1 end
    a, b = math.max(1, a), math.min(n, b)
    if text then
      if a > b then return "" end
      if n == #t then return t:sub(a, b) end
      return t:sub(utf8.offset(t, a), utf8.offset(t, b + 1) - 1)
    end
    return zwei.tbl.slice(t, a, b)
  end })
K("field", { title = "Get Field", icon = "text.magnifyingglass", group = "Lists",
  keywords = "property key path pluck json path attribute", summary = "A value inside a table: a.b.1, $.a[0] or items.*.name",
  fields = { { "path", "name" } },
  presets = { { title = "JSON Path", icon = "curlybraces.square", group = "Data", args = { "$.items[0].name" }, keywords = "jsonpath query extract" } },
  run = function(input, cfg, ctx) return zwei.tbl.get(input, ctx.text(cfg[1] or "")) end })
K("put", { title = "Set Field", icon = "square.and.pencil", group = "Lists", keywords = "property key assign update table",
  summary = "A copy of the input table with one field changed",
  fields = { { "path", "name" }, { "value", "" } },
  run = function(input, cfg, ctx)
    local t = type(input) == "table" and zwei.tbl.copy(input, true) or {}
    return zwei.tbl.set(t, ctx.text(cfg[1]), ctx.value(cfg[2]))
  end })

local function key_of(by)
  if by == nil or by == "" then return function(v) return v end end
  return function(v) return zwei.tbl.get(v, by) end
end

local function less(a, b)
  local ta, tb = type(a), type(b)
  if ta == "number" and tb == "number" then return a < b end
  if ta == "number" then return true end
  if tb == "number" then return false end
  return tostring(a):lower() < tostring(b):lower()
end

K("sort", { title = "Sort", icon = "arrow.up.arrow.down", group = "Lists", keywords = "order arrange ascending descending",
  summary = "Sorts numbers before text, case-insensitive; optionally by a field",
  fields = { { "by", "", key = "by", hint = "field path" }, { "desc", false, key = "desc" } },
  run = function(input, cfg)
    local t, key = { table.unpack(list(input)) }, key_of(cfg.by)
    table.sort(t, function(a, b)
      if cfg.desc then return less(key(b), key(a)) end
      return less(key(a), key(b))
    end)
    return t
  end })
K("unique", { title = "Unique", icon = "rectangle.on.rectangle.slash", group = "Lists", keywords = "dedupe distinct duplicates",
  summary = "Drops repeated items", fields = { { "by", "", key = "by", hint = "field path" } },
  run = function(input, cfg)
    local seen, out, key = {}, {}, key_of(cfg.by)
    for _, v in ipairs(list(input)) do
      local k = key(v)
      k = type(k) == "table" and zwei.json.encode(k) or k
      if k ~= nil and not seen[k] then
        seen[k] = true
        out[#out + 1] = v
      end
    end
    return out
  end })
K("reverse", { title = "Reverse", icon = "arrow.left.arrow.right", group = "Lists", keywords = "backwards flip invert",
  summary = "Reverses a list or text",
  run = function(input)
    if type(input) == "string" then return zwei.str.reverse(input) end
    return zwei.tbl.reverse(list(input))
  end })
K("flatten", { title = "Flatten", icon = "square.stack.3d.down.right", group = "Lists", keywords = "nested merge concat",
  summary = "Joins nested lists into one", fields = { { "deep", false, key = "deep" } },
  run = function(input, cfg) return zwei.tbl.flatten(list(input), cfg.deep) end })
K("shuffle", { title = "Shuffle", icon = "shuffle", group = "Lists", keywords = "random order mix",
  summary = "Random order", run = function(input) return zwei.tbl.shuffle(list(input)) end })
K("filter", { title = "Filter", icon = "line.3.horizontal.decrease", group = "Lists", ports = { "out", "no" },
  labels = { out = "kept", no = "dropped" }, keywords = "keep where select remove matching",
  summary = "Keeps items that pass the test; the rest go to dropped",
  fields = { { "test", "input ~= \"\"", type = "expr" } },
  run = function(input, cfg, ctx)
    local test, keep, drop = ctx:test(cfg[1]), {}, {}
    for _, v in ipairs(list(input)) do
      if test(v) then keep[#keep + 1] = v else drop[#drop + 1] = v end
    end
    if #keep == 0 then return drop, "no" end
    if #drop > 0 and ctx:has("no") then ctx:follow("no", drop) end
    return keep
  end })
K("map", { title = "Transform", icon = "wand.and.stars", group = "Lists", keywords = "map each convert template",
  summary = "Rewrites each item with a template or function",
  fields = { { "with", "{input}", type = "code" } },
  run = function(input, cfg, ctx)
    local f = type(cfg[1]) == "function" and cfg[1] or function(v) return ctx.value(cfg[1] or "{input}", v) end
    if type(input) == "table" then
      local out = {}
      for i, v in ipairs(input) do out[i] = f(v, ctx) end
      return out
    end
    return f(input, ctx)
  end })
K("find", { title = "Find Item", icon = "magnifyingglass", group = "Lists", ports = { "out", "no" },
  labels = { out = "found", no = "none" }, keywords = "search first matching lookup",
  summary = "The first item that passes the test", fields = { { "test", "input ~= \"\"", type = "expr" } },
  run = function(input, cfg, ctx)
    local test = ctx:test(cfg[1])
    for _, v in ipairs(list(input)) do
      if test(v) then return v end
    end
    return input, "no"
  end })
K("count", { title = "Count Matching", icon = "number.circle", group = "Lists", keywords = "how many tally",
  summary = "How many items pass the test", fields = { { "test", "input ~= \"\"", type = "expr" } },
  run = function(input, cfg, ctx) return zwei.tbl.count(list(input), ctx:test(cfg[1])) end })

local function numbers(input, by)
  local key, out = key_of(by), {}
  for _, v in ipairs(list(input)) do
    local n = tonumber(key(v))
    if n then out[#out + 1] = n end
  end
  return out
end

K("sum", { title = "Sum", icon = "sum", group = "Lists", keywords = "total add numbers",
  summary = "Adds up the numbers", fields = { { "by", "", key = "by", hint = "field path" } },
  run = function(input, cfg) return zwei.tbl.sum(numbers(input, cfg.by)) end })
K("avg", { title = "Average", icon = "divide", group = "Lists", keywords = "mean numbers",
  summary = "Average of the numbers", fields = { { "by", "", key = "by", hint = "field path" } },
  run = function(input, cfg)
    local ns = numbers(input, cfg.by)
    if #ns == 0 then return nil end
    return zwei.tbl.sum(ns) / #ns
  end })
K("min", { title = "Minimum", icon = "arrow.down.to.line.compact", group = "Lists", keywords = "smallest lowest least",
  summary = "The smallest item, optionally by a field", fields = { { "by", "", key = "by", hint = "field path" } },
  run = function(input, cfg) return (zwei.tbl.min(list(input), (cfg.by or "") ~= "" and cfg.by or nil)) end })
K("max", { title = "Maximum", icon = "arrow.up.to.line.compact", group = "Lists", keywords = "largest highest most",
  summary = "The largest item, optionally by a field", fields = { { "by", "", key = "by", hint = "field path" } },
  run = function(input, cfg) return (zwei.tbl.max(list(input), (cfg.by or "") ~= "" and cfg.by or nil)) end })
K("tablekeys", { title = "Keys", icon = "key", group = "Lists", keywords = "table fields names properties",
  summary = "The field names of a table, sorted",
  run = function(input) return zwei.tbl.keys(type(input) == "table" and input or {}) end })
K("values", { title = "Values", icon = "tablecells", group = "Lists", keywords = "table fields",
  summary = "The values of a table, ordered by key",
  run = function(input) return zwei.tbl.values(type(input) == "table" and input or {}) end })
K("groupby", { title = "Group By", icon = "square.grid.3x1.below.line.grid.1x2", group = "Lists",
  keywords = "bucket categorize partition", summary = "A table of lists keyed by a field",
  fields = { { "by", "kind" } },
  run = function(input, cfg) return zwei.tbl.group(list(input), cfg[1]) end })

-- Text

K("text", { title = "Text", icon = "text.cursor", group = "Text", keywords = "template format string compose write",
  summary = "Text with {input}, {var.name}, {input.field|url} and more filled in",
  fields = { { "text", "{input}", type = "text" } },
  run = function(_, cfg, ctx) return ctx.text(cfg[1] or "{input}") end })
K("format", { title = "Format", icon = "textformat.123", group = "Text", keywords = "printf sprintf pad decimals",
  summary = "string.format with the input as arguments", fields = { { "pattern", "%s" } },
  run = function(input, cfg) return string.format(cfg[1] or "%s", table.unpack(list(input))) end })
K("match", { title = "Match Pattern", icon = "text.viewfinder", group = "Text", ports = { "out", "no" },
  labels = { out = "match", no = "none" }, keywords = "regex pattern capture extract find lua",
  summary = "Captures from a Lua pattern; All returns every match",
  fields = { { "pattern", "(%d+)" }, { "all", false, key = "all" } },
  run = function(input, cfg, ctx)
    local s, pat = show(input), ctx.text(cfg[1] or "(%d+)")
    if cfg.all then
      local out = {}
      local capture = s:gmatch(pat)
      while true do
        local values = { capture() }
        if #values == 0 then break end
        out[#out + 1] = #values == 1 and values[1] or values
      end
      if #out == 0 then return input, "no" end
      return out
    end
    local caps = table.pack(s:match(pat))
    if caps.n == 0 or caps[1] == nil then return input, "no" end
    if caps.n == 1 then return caps[1] end
    return { table.unpack(caps, 1, caps.n) }
  end })
K("replace", { title = "Replace", icon = "arrow.left.arrow.right", group = "Text", keywords = "substitute gsub swap",
  summary = "Replaces a Lua pattern, or plain text with Plain",
  fields = { { "find", "", key = "find" }, { "with", "", key = "with" }, { "plain", false, key = "plain" } },
  run = function(input, cfg)
    local s = show(input)
    if (cfg.find or "") == "" then return s end
    if cfg.plain then
      local out, at = {}, 1
      while true do
        local a, b = s:find(cfg.find, at, true)
        if not a then break end
        out[#out + 1] = s:sub(at, a - 1) .. (cfg.with or "")
        at = b + 1
      end
      return table.concat(out) .. s:sub(at)
    end
    return (s:gsub(cfg.find, cfg.with or ""))
  end })
K("split", { title = "Split", icon = "scissors", group = "Text", keywords = "separate divide tokens comma",
  summary = "Splits text into a list", fields = { { "separator", "," } },
  run = function(input, cfg) return zwei.str.split(show(input), cfg[1] or ",", true) end })
K("join", { title = "Join", icon = "link", group = "Text", keywords = "combine concat glue list to text",
  summary = "Joins a list into text", fields = { { "separator", "\n" } },
  run = function(input, cfg)
    local out = {}
    for i, v in ipairs(list(input)) do out[i] = show(v) end
    return table.concat(out, cfg[1] or "\n")
  end })
K("lines", { title = "Lines", icon = "text.justify.left", group = "Text", keywords = "split newline rows",
  summary = "Splits text into lines", fields = { { "blank", false, key = "blank" }, { "trim", true, key = "trim" } },
  run = function(input, cfg)
    local out = {}
    for _, l in ipairs(zwei.str.lines(show(input))) do
      if cfg.trim ~= false then l = zwei.str.trim(l) end
      if cfg.blank or l:find("%S") then out[#out + 1] = l end
    end
    return out
  end })
K("trim", { title = "Trim", icon = "arrow.right.and.line.vertical.and.arrow.left", group = "Text",
  keywords = "whitespace strip spaces", summary = "Removes surrounding whitespace",
  run = function(input)
    if type(input) == "table" then return zwei.tbl.map(input, function(v) return zwei.str.trim(show(v)) end) end
    return zwei.str.trim(show(input))
  end })
K("case", { title = "Change Case", icon = "textformat", group = "Text", keywords = "upper lower title camel snake slug kebab",
  summary = "UPPER, lower, Title, Sentence, slug, snake_case, kebab-case, camelCase or PascalCase",
  fields = { { "case", "lower", choices = { "upper", "lower", "title", "sentence", "slug", "snake", "kebab", "camel", "pascal" } } },
  presets = { { title = "Uppercase", icon = "textformat.size.larger", args = { "upper" } },
              { title = "Slugify", icon = "link.badge.plus", args = { "slug" }, keywords = "url friendly" } },
  run = function(input, cfg) return zwei.str.case(show(input), cfg[1] or "lower") end })

local CODECS <const> = { "url", "base64", "html", "hex", "json" }
local ENC <const> = { url = function(s) return zwei.url.encode(s) end, base64 = function(s) return zwei.str.b64(s) end,
                      html = function(s) return zwei.str.html(s) end, hex = function(s) return zwei.str.hex(s) end }
local DEC <const> = { url = function(s) return zwei.url.decode(s) end, base64 = function(s) return zwei.str.unb64(s) end,
                      html = function(s) return zwei.str.unhtml(s) end, hex = function(s) return zwei.str.unhex(s) end }

K("encode", { title = "Encode", icon = "lock.doc", group = "Text", keywords = "url encode base64 escape html hex percent",
  summary = "URL, Base64, HTML, hex or JSON encoding", fields = { { "as", "url", choices = CODECS } },
  presets = { { title = "URL Encode", icon = "link", args = { "url" }, keywords = "percent escape" },
              { title = "Base64 Encode", icon = "lock.doc", args = { "base64" } } },
  run = function(input, cfg)
    if cfg[1] == "json" then return zwei.json.encode(input) end
    return ENC[cfg[1] or "url"](show(input))
  end })
K("decode", { title = "Decode", icon = "lock.open", group = "Text", keywords = "url decode base64 unescape html hex",
  summary = "Undoes URL, Base64, HTML, hex or JSON encoding", fields = { { "as", "url", choices = CODECS } },
  presets = { { title = "URL Decode", icon = "link", args = { "url" }, keywords = "percent unescape" },
              { title = "Base64 Decode", icon = "lock.open", args = { "base64" } } },
  run = function(input, cfg)
    if cfg[1] == "json" then return decoded(show(input)) end
    return DEC[cfg[1] or "url"](show(input))
  end })
K("hash", { title = "Hash", icon = "number.square", group = "Text", keywords = "md5 sha1 sha256 checksum digest",
  summary = "Hex digest of the text", fields = { { "algorithm", "sha256", choices = { "md5", "sha1", "sha256", "sha512" } } },
  run = function(input, cfg) return zwei.str.hash(show(input), cfg[1]) end })
K("truncate", { title = "Truncate", icon = "text.badge.minus", group = "Text", keywords = "shorten limit ellipsis",
  summary = "Cuts text to a length with …", fields = { { "length", 80, type = "number" } },
  run = function(input, cfg) return zwei.str.truncate(show(input), tonumber(cfg[1]) or 80) end })
K("extract", { title = "Extract", icon = "text.magnifyingglass", group = "Text",
  keywords = "find urls links emails numbers hashtags mentions words", summary = "Every URL, email, number, hashtag, mention or word",
  fields = { { "what", "urls", choices = { "urls", "emails", "numbers", "hashtags", "mentions", "words" } } },
  presets = { { title = "Extract URLs", icon = "link", args = { "urls" } }, { title = "Extract Emails", icon = "at", args = { "emails" } } },
  run = function(input, cfg) return zwei.str.extract(show(input), cfg[1]) end })

-- Data

K("json", { title = "JSON", icon = "curlybraces", group = "Data", keywords = "parse decode encode serialize",
  summary = "Parses JSON text, or writes a value as JSON",
  fields = { { "mode", "decode", key = "mode", choices = { "decode", "encode" } }, { "pretty", true, key = "pretty" } },
  presets = { { title = "To JSON", icon = "curlybraces.square", args = { { key = "mode", value = "encode" } } } },
  run = function(input, cfg)
    if cfg.mode == "encode" then return zwei.json.encode(input, cfg.pretty ~= false) end
    return decoded(show(input))
  end })
K("csv", { title = "CSV", icon = "tablecells", group = "Data", keywords = "spreadsheet comma tsv parse rows table",
  summary = "Parses CSV into rows (keyed by the header row), or writes rows as CSV",
  fields = { { "mode", "parse", key = "mode", choices = { "parse", "write" } }, { "header", true, key = "header" },
             { "sep", ",", key = "sep" } },
  run = function(input, cfg)
    if cfg.mode == "write" then return zwei.str.tocsv(list(input), { sep = cfg.sep }) end
    return zwei.str.csv(show(input), { header = cfg.header ~= false, sep = cfg.sep })
  end })
K("math", { title = "Calculate", icon = "function", group = "Data", keywords = "math expression arithmetic formula number",
  summary = "A Lua expression: num * 2, floor(num / 3), #input, vars.total + 1",
  fields = { { "expr", "num * 2", type = "expr" } },
  run = function(_, cfg, ctx) return (ctx:eval(cfg[1] or "num * 2")) end })

local function grouped(s)
  local sign, int, frac = s:match("^(-?)(%d+)(.*)$")
  if not int then return s end
  return sign .. int:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "") .. frac
end

local NUMBER <const> = {
  decimal = function(n, d) return grouped(string.format("%." .. d .. "f", n)) end,
  plain = function(n, d) return string.format("%." .. d .. "f", n) end,
  percent = function(n, d) return string.format("%." .. d .. "f%%", n * 100) end,
  currency = function(n, d, sym) return (n < 0 and "-" or "") .. sym .. grouped(string.format("%." .. d .. "f", math.abs(n))) end,
  bytes = function(n, d)
    local units, i = { "B", "KB", "MB", "GB", "TB", "PB" }, 1
    while math.abs(n) >= 1000 and i < #units do n, i = n / 1000, i + 1 end
    if i == 1 then return string.format("%d B", math.floor(n)) end
    return string.format("%." .. d .. "f %s", n, units[i])
  end,
  duration = function(n) return zwei.time.fmt(n, "long") end,
  ordinal = function(n)
    n = math.floor(n)
    local s = ({ "st", "nd", "rd" })[n % 10]
    if not s or (n % 100 >= 11 and n % 100 <= 13) then s = "th" end
    return n .. s
  end,
}

K("number", { title = "Format Number", icon = "number", group = "Data", keywords = "decimals currency percent bytes round",
  summary = "Decimal, plain, percent, currency, bytes, duration or ordinal",
  fields = { { "style", "decimal", choices = { "decimal", "plain", "percent", "currency", "bytes", "duration", "ordinal" } },
             { "decimals", 2, key = "decimals", type = "number" }, { "symbol", "$", key = "symbol" } },
  run = function(input, cfg)
    local n = tonumber(input)
    if not n then error("Format Number needs a number, got " .. show(input), 0) end
    local style = NUMBER[cfg[1] or "decimal"]
    if not style then error("Unknown number style " .. tostring(cfg[1]), 0) end
    return style(n, math.max(0, math.min(20, math.floor(tonumber(cfg.decimals) or 2))), cfg.symbol or "$")
  end })
K("now", { title = "Current Date", icon = "calendar", group = "Data", keywords = "today time timestamp clock",
  summary = "The current time: unix seconds, or text with a format", fields = { { "format", "", hint = "iso, date, %H:%M…" } },
  run = function(_, cfg) return (cfg[1] or "") ~= "" and zwei.time.stamp(os.time(), cfg[1]) or os.time() end })

local STAMPS <const> = { "datetime", "date", "time", "iso", "long", "short", "rfc", "stamp", "ago", "unix" }

K("datefmt", { title = "Format Date", icon = "calendar.badge.clock", group = "Data", keywords = "date time strftime display relative ago",
  summary = "A date as text: a preset or a strftime pattern", fields = { { "format", "datetime", suggest = "dates" } },
  presets = { { title = "Time Ago", icon = "clock.arrow.circlepath", args = { "ago" }, keywords = "relative" } },
  run = function(input, cfg)
    local t = zwei.time.date(input) or error("can't read date " .. show(input), 0)
    return zwei.time.stamp(t, (cfg[1] or "") ~= "" and cfg[1] or "datetime")
  end })
K("dateparse", { title = "Parse Date", icon = "calendar.badge.plus", group = "Data", keywords = "read date natural language unix",
  summary = "Unix time from text like 2026-12-07 14:00, tomorrow 9am, in 2h or Dec 25",
  run = function(input) return zwei.time.date(one(input)) or error("can't read date " .. show(input), 0) end })
K("dateadd", { title = "Add to Date", icon = "calendar.badge.plus", group = "Data", keywords = "later earlier offset shift",
  summary = "Moves a date by a duration such as 1d, 2h30m or -1w", fields = { { "amount", "1d", type = "duration" } },
  run = function(input, cfg)
    local s = tostring(cfg[1] or "0")
    local sign = s:sub(1, 1) == "-" and -1 or 1
    local d = zwei.time.parse((s:gsub("^[+-]", ""))) or error("can't read duration " .. s, 0)
    local date = (input == nil or input == "") and os.time() or zwei.time.date(input)
    if not date then error("can't read date " .. show(input), 0) end
    return date + sign * d
  end })
K("datediff", { title = "Date Difference", icon = "calendar.day.timeline.left", group = "Data", keywords = "between until since days",
  summary = "How long from another date to the input, in a unit",
  fields = { { "since", "now" }, { "unit", "days", key = "unit", choices = { "seconds", "minutes", "hours", "days", "weeks" } } },
  run = function(input, cfg, ctx)
    local a = zwei.time.date(input) or error("can't read date " .. show(input), 0)
    local b = zwei.time.date(ctx.text(cfg[1] or "now")) or error("can't read date " .. tostring(cfg[1]), 0)
    local per = ({ seconds = 1, minutes = 60, hours = 3600, days = 86400, weeks = 604800 })[cfg.unit or "days"]
    local d = (a - b) / per
    return d == math.floor(d) and math.floor(d) or d
  end })
K("random", { title = "Random", icon = "dice", group = "Data", keywords = "pick choice number uuid chance",
  summary = "A random item from the input list, a number, or a UUID",
  fields = { { "mode", "item", choices = { "item", "number", "uuid" } }, { "min", 1, key = "min", type = "number" },
             { "max", 100, key = "max", type = "number" } },
  presets = { { title = "UUID", icon = "number", args = { "uuid" } } },
  run = function(input, cfg)
    if cfg[1] == "number" then return math.random(math.floor(cfg.min or 1), math.floor(cfg.max or 100)) end
    if cfg[1] == "uuid" then return zwei.str.uuid() end
    local t = list(input)
    if #t > 0 then return t[math.random(#t)] end
  end })

local function store(ctx)
  return zwei.store("flow." .. zwei.str.slug(ctx.flow.meta.name or zwei.path.stem(ctx.flow.path or "flow")))
end

K("store", { title = "Stored Value", icon = "externaldrive", group = "Data", keywords = "persist save remember counter database key value",
  summary = "Keeps values between runs of this workflow: get, set, add, append or delete",
  fields = { { "key", "count" }, { "mode", "get", key = "mode", choices = { "get", "set", "add", "append", "delete" } },
             { "value", "", key = "value", hint = "the input when empty" } },
  presets = { { title = "Save Value", icon = "square.and.arrow.down", args = { "last", { key = "mode", value = "set" } } },
              { title = "Increment Counter", icon = "plus.circle", args = { "count", { key = "mode", value = "add" }, { key = "value", value = 1 } } } },
  run = function(input, cfg, ctx)
    local s, k = store(ctx), ctx.text(cfg[1] or "count")
    local v = input
    if cfg.value ~= nil and cfg.value ~= "" then v = ctx.value(cfg.value) end
    local mode = cfg.mode or "get"
    if mode == "get" then return s[k] end
    if mode == "set" then
      if v == nil then error("Provide a value to store, or choose delete", 0) end
      s[k] = plain(v)
      return input, "out"
    end
    if mode == "add" then
      s[k] = (tonumber(s[k]) or 0) + (tonumber(v) or 1)
      return s[k]
    end
    if mode == "append" then
      local t = type(s[k]) == "table" and s[k] or {}
      t[#t + 1] = plain(v)
      s[k] = t
      return t
    end
    if mode ~= "delete" then error("Choose a stored value action", 0) end
    s[k] = nil
    return input, "out"
  end })
K("env", { title = "Environment Variable", icon = "dollarsign.square", group = "Data", keywords = "env path home shell",
  summary = "A variable from the environment", fields = { { "name", "HOME" } },
  run = function(_, cfg) return os.getenv(cfg[1] or "") end })
K("secret", { title = "Secret", icon = "key.horizontal", group = "Data", keywords = "keychain password token api key credential",
  summary = "Reads a secret from the Keychain, or saves the input with Save",
  fields = { { "name", "api-token" }, { "save", false, key = "save" } },
  run = function(input, cfg)
    if cfg.save then
      assert(zwei.store.secret(cfg[1], show(input)), "could not save to the Keychain")
      return input, "out"
    end
    return zwei.store.secret(cfg[1]) or error("no secret named " .. tostring(cfg[1]) .. " in the Keychain", 0)
  end })

-- Files

local function target(input, cfg, ctx)
  local v = cfg[1]
  if v ~= nil and v ~= "" then return zwei.path.expand(ctx.text(v)) end
  return zwei.path.expand(show(one(input)))
end

K("read", { title = "Read File", icon = "doc.text", group = "Files", keywords = "open contents load text",
  summary = "The contents of a file", fields = { { "path", "", type = "path", hint = "the input when empty" } },
  run = function(input, cfg, ctx) return assert(zwei.fs.read(target(input, cfg, ctx))) end })
K("write", { title = "Write File", icon = "square.and.arrow.down", group = "Files", keywords = "save output create append",
  summary = "Saves the input to a file",
  fields = { { "path", "~/Desktop/out.txt", type = "path" }, { "append", false, key = "append" } },
  presets = { { title = "Append to File", icon = "text.append", args = { "~/Desktop/log.txt", { key = "append", value = true } }, keywords = "log add line" } },
  run = function(input, cfg, ctx)
    local p = zwei.path.expand(ctx.text(cfg[1]))
    local s = show(input)
    if cfg.append and s:sub(-1) ~= "\n" then s = s .. "\n" end
    assert(zwei.fs.write(p, s, { append = cfg.append }))
    return input, "out"
  end })
K("ls", { title = "List Folder", icon = "folder", group = "Files", keywords = "directory contents files ls",
  summary = "Paths in a folder",
  fields = { { "path", "~/Downloads", type = "folder" }, { "sort", "name", key = "sort", choices = { "name", "newest", "oldest", "largest" } },
             { "hidden", false, key = "hidden" } },
  run = function(input, cfg, ctx)
    local entries, err = zwei.fs.list(target(input, cfg, ctx), { hidden = cfg.hidden })
    if err then error(err, 0) end
    local mode = cfg.sort or "name"
    if mode ~= "name" then
      for i, e in ipairs(entries) do
        yield_round(i)
        e.stat = zwei.fs.stat(e.path) or { mtime = 0, size = 0 }
      end
      table.sort(entries, function(a, b)
        if mode == "newest" then return a.stat.mtime > b.stat.mtime end
        if mode == "oldest" then return a.stat.mtime < b.stat.mtime end
        return a.stat.size > b.stat.size
      end)
    else
      for _, e in ipairs(entries) do e.key = e.name:lower() end
      table.sort(entries, function(a, b) return a.key < b.key end)
    end
    return zwei.tbl.map(entries, function(e) return e.path end)
  end })
K("glob", { title = "Match Files", icon = "doc.on.doc", group = "Files", keywords = "glob wildcard pattern find *.png",
  summary = "Paths matching a wildcard pattern", fields = { { "pattern", "~/Downloads/*.png", type = "path" } },
  run = function(_, cfg, ctx) return zwei.fs.glob(zwei.path.expand(ctx.text(cfg[1]))) end })
K("spotlight", { title = "Find Files", icon = "magnifyingglass.circle", group = "Files", keywords = "spotlight search mdfind name",
  summary = "Spotlight search by name", fields = { { "name", "{input}" }, { "within", "", key = "within", type = "folder" },
                                                 { "limit", 50, key = "limit", type = "number" } },
  run = function(_, cfg, ctx)
    local hits, err = zwei.fs.search { name = ctx.text(cfg[1] or "{input}"), within = (cfg.within or "") ~= "" and { cfg.within } or nil,
                                       limit = tonumber(cfg.limit) }
    if err then error(err, 0) end
    return hits
  end })

local function relocate(input, cfg, ctx, moving)
  local out = assert(N.fs_relocate(paths(input), ctx.text(cfg[1]), moving))
  return type(input) == "table" and out or out[1]
end

K("move", { title = "Move Files", icon = "folder.badge.minus", group = "Files", keywords = "mv relocate organize",
  summary = "Moves the input paths into a folder (or to a path)", fields = { { "to", "~/Documents", type = "folder" } },
  run = function(input, cfg, ctx) return relocate(input, cfg, ctx, true) end })
K("copyfile", { title = "Copy Files", icon = "plus.rectangle.on.folder", group = "Files", keywords = "cp duplicate backup",
  summary = "Copies the input paths into a folder (or to a path)", fields = { { "to", "~/Documents", type = "folder" } },
  run = function(input, cfg, ctx) return relocate(input, cfg, ctx, false) end })
K("rename", { title = "Rename Files", icon = "pencil", group = "Files", keywords = "rename batch name extension",
  summary = "Renames in place with {name}, {stem}, {ext}, {index} and {date}", fields = { { "name", "{stem}-{date}.{ext}" } },
  run = function(input, cfg, ctx)
    local files, out, seen, sources = paths(input), {}, {}, {}
    for i, p in ipairs(files) do
      assert(N.fs_target(p, true))
      local parts = { name = zwei.path.base(p), stem = zwei.path.stem(p), ext = zwei.path.ext(p) or "", index = i }
      local name = expand(cfg[1], p, ctx, parts)
      if name == "" or name == "." or name == ".." or name:find("/", 1, true) then
        error(("Rename Files: “%s” is not a file name. Use a name without “/”."):format(name), 0)
      end
      local to = zwei.path.join(zwei.path.dir(p), name)
      assert(N.fs_target(to))
      if sources[p] then error("Rename Files: repeated input " .. p, 0) end
      sources[p] = true
      if not zwei.fs.exists(p) then error("Rename Files: missing " .. p, 0) end
      if seen[to] or (to ~= p and zwei.fs.exists(to)) then
        error(("Rename Files: %s already exists. Add {index} to the name."):format(name), 0)
      end
      seen[to], out[i] = true, to
    end
    local count = 0
    for i, p in ipairs(files) do
      if out[i] ~= p then
        local ok, err = N.fs_move_exclusive(p, out[i])
        if not ok then error(("Rename Files: %d renamed before %s failed (%s)"):format(count, p, err), 0) end
        count = count + 1
      end
    end
    return type(input) == "table" and out or out[1]
  end })
K("trash", { title = "Move to Trash", icon = "trash", group = "Files", keywords = "delete remove bin",
  summary = "Moves the input paths to the Trash",
  run = function(input)
    local files = paths(input)
    for _, p in ipairs(files) do assert(N.fs_target(p, true)) end
    for _, p in ipairs(files) do assert(zwei.fs.trash(p)) end
    return input, "out"
  end })
K("stat", { title = "File Info", icon = "info.circle", group = "Files", keywords = "stat size date modified metadata",
  summary = "{path, name, ext, size, dir, mtime}",
  run = function(input)
    local function info(p)
      local s = zwei.fs.stat(p)
      if not s then return nil end
      return { path = p, name = zwei.path.base(p), ext = zwei.path.ext(p) or "", size = s.size, dir = s.dir,
               mtime = s.mtime }
    end
    if type(input) == "table" then
      local out = {}
      for i, p in ipairs(paths(input)) do
        yield_round(i)
        out[#out + 1] = info(p)
      end
      return out
    end
    return info(zwei.path.expand(show(input)))
  end })
K("exists", { title = "File Exists", icon = "questionmark.folder", group = "Files", ports = { "out", "no" },
  labels = { out = "yes", no = "no" }, keywords = "check present missing", summary = "Checks a path exists",
  fields = { { "path", "", type = "path", hint = "the input when empty" } },
  run = function(input, cfg, ctx) return input, zwei.fs.exists(target(input, cfg, ctx)) and "out" or "no" end })
K("tmpfile", { title = "Temporary File", icon = "doc.badge.clock", group = "Files", keywords = "temp scratch tmp",
  summary = "A new temporary file holding the input", fields = { { "ext", "txt" } },
  run = function(input, cfg)
    local p = zwei.fs.tmp("zwei-" .. os.time() .. "-" .. math.random(1e6) .. ((cfg[1] or "") ~= "" and ("." .. cfg[1]) or ""))
    assert(zwei.fs.write(p, input ~= nil and show(input) or ""))
    return p
  end })
K("mkdir", { title = "New Folder", icon = "folder.badge.plus", group = "Files", keywords = "create directory mkdir",
  summary = "Creates a folder (and its parents)", fields = { { "path", "~/Desktop/New Folder", type = "folder" } },
  run = function(_, cfg, ctx)
    local p = zwei.path.expand(ctx.text(cfg[1]))
    assert(zwei.fs.mkdir(p))
    return p
  end })
K("path", { title = "Path Part", icon = "point.topleft.down.to.point.bottomright.curvepath", group = "Files",
  keywords = "dirname basename extension stem folder name", summary = "Folder, name, stem, extension, full or short form",
  fields = { { "part", "name", choices = { "folder", "name", "stem", "ext", "full", "short" } } },
  run = function(input, cfg)
    local fn = ({ folder = zwei.path.dir, name = zwei.path.base, stem = zwei.path.stem,
                  ext = function(p) return zwei.path.ext(p) or "" end, full = zwei.path.expand,
                  short = zwei.path.short })[cfg[1] or "name"]
    if type(input) == "table" then return zwei.tbl.map(input, function(p) return fn(tostring(p)) end) end
    return fn(show(input))
  end })
K("reveal", { title = "Reveal in Finder", icon = "folder", group = "Files", keywords = "show finder locate",
  summary = "Shows the input path in Finder",
  run = pass(function(input) zwei.open(zwei.path.expand(show(one(input))), { reveal = true }) end) })

-- Apps

K("open", { title = "Open", icon = "arrow.up.forward.square", group = "Apps", keywords = "launch url file browser with",
  summary = "Opens files, URLs or apps, optionally with a specific app",
  fields = { { "target", "{input}" }, { "with", "", key = "with", type = "app", suggest = "apps" } },
  presets = {
    { title = "Open URL in Browser", icon = "safari", group = "Web", args = { "{input}", { key = "with", value = "Safari" } }, keywords = "chrome safari browser link" },
    { title = "Search the Web", icon = "magnifyingglass", group = "Web", args = { "https://www.google.com/search?q={input|url}" }, keywords = "google query" },
    { title = "Open With App", icon = "arrow.up.forward.app", group = "Files", args = { "{input}", { key = "with", value = "TextEdit" } } },
  },
  run = function(input, cfg, ctx)
    local list_ = cfg[1] and ctx.value(cfg[1]) or input
    for _, v in ipairs(list(list_)) do
      local s = tostring(v)
      if not s:find("^%a[%w+.-]*:") then s = zwei.path.expand(s) end
      zwei.open(s, { with = (cfg.with or "") ~= "" and cfg.with or nil })
    end
    return input, "out"
  end })
K("launch", { title = "Open App", icon = "app", group = "Apps", keywords = "launch start application run",
  summary = "Opens an app, passing input files to it", fields = { { "app", "Safari", type = "app", suggest = "apps" },
                                                               { "hide", false, key = "hide" } },
  run = function(input, cfg)
    assert(zwei.app.open(cfg[1], { files = type(input) == "table" and input or nil, hide = cfg.hide }))
    return input, "out"
  end })

local function app(name)
  if name == nil or name == "" then return zwei.app.front() end
  return zwei.app.find(name)
end

K("quit", { title = "Quit App", icon = "xmark.app", group = "Apps", keywords = "close exit terminate kill application",
  summary = "Quits an app (the front app when empty)", fields = { { "app", "", type = "app", suggest = "apps" } },
  run = pass(function(_, cfg)
    local a = app(cfg[1])
    if a and a.pid then a:quit() end
  end) })
K("hide", { title = "Hide App", icon = "eye.slash", group = "Apps", keywords = "conceal minimize application",
  summary = "Hides an app (the front app when empty)", fields = { { "app", "", type = "app", suggest = "apps" } },
  run = pass(function(_, cfg)
    local a = app(cfg[1])
    if a and a.pid then a:hide() end
  end) })
K("activate", { title = "Activate App", icon = "macwindow.on.rectangle", group = "Apps", keywords = "focus bring front switch to",
  summary = "Brings an app to the front, opening it if needed", fields = { { "app", "Finder", type = "app", suggest = "apps" } },
  run = pass(function(_, cfg)
    local a = zwei.app.find(cfg[1])
    if a and a.pid then a:focus() else assert(zwei.app.open(cfg[1])) end
  end) })
K("apps", { title = "Running Apps", icon = "square.grid.3x3", group = "Apps", keywords = "list open processes applications",
  summary = "Names of the running apps",
  run = function() return zwei.tbl.map(zwei.app.running(), function(a) return a.name end) end })
K("frontapp", { title = "Front App", icon = "app.badge.checkmark", group = "Apps", keywords = "frontmost active current application",
  summary = "The name of the app in front",
  run = function() local a = zwei.app.front() return a and a.name end })

local SPOTS <const> = zwei.win.positions

K("window", { title = "Move Window", icon = "macwindow", group = "Apps", keywords = "resize snap tile layout half third maximize",
  summary = "Moves the front window (or an app's) to a position",
  fields = { { "position", "left", choices = SPOTS }, { "app", "", key = "app", type = "app", suggest = "apps" } },
  presets = { { title = "Maximize Window", icon = "macwindow.badge.plus", args = { "max" }, keywords = "fill full" },
              { title = "Window to Next Screen", icon = "display.2", args = { "next-screen" }, keywords = "monitor display" } },
  run = pass(function(_, cfg)
    local name, w = cfg.app or "", nil
    -- A just-opened app takes a moment to show its first window.
    for _ = 1, name ~= "" and 30 or 1 do
      if name ~= "" then
        local a = zwei.app.find(name)
        w = a and a.pid and a:windows()[1]
      else
        w = zwei.win.front()
      end
      if w then break end
      zwei.wait(0.1)
    end
    if not w then error(name ~= "" and ("No window for " .. name .. ". Open the app first.") or "No window to move", 0) end
    if not w:move(cfg[1] or "left", { gap = zwei.option.get("windows.gap", 0) }) then
      error("Couldn’t move this window. Check Accessibility access and try again.", 0)
    end
  end) })
K("windows", { title = "Window List", icon = "rectangle.stack", group = "Apps", keywords = "titles open windows",
  summary = "Titles of open windows (of one app when set)", fields = { { "app", "", type = "app", suggest = "apps" } },
  run = function(_, cfg)
    local ws
    if (cfg[1] or "") ~= "" then
      local a = zwei.app.find(cfg[1])
      ws = a and a.pid and a:windows() or {}
    else
      ws = zwei.win.list()
    end
    return zwei.tbl.map(ws, function(w) return w.title end)
  end })
K("menuitem", { title = "Click Menu Item", icon = "filemenu.and.selection", group = "Apps", keywords = "menu bar command click",
  summary = "Clicks a menu item such as File > New Window", fields = { { "path", "File > New Window" },
                                                                    { "app", "", key = "app", type = "app", suggest = "apps" } },
  run = pass(function(_, cfg, ctx)
    local a = app(cfg.app)
    if not a then error("app not running", 0) end
    a:click(zwei.str.split(ctx.text(cfg[1]), "%s*>%s*"))
  end) })
K("space", { title = "Switch Space", icon = "rectangle.split.3x1", group = "Apps", keywords = "desktop mission control spaces",
  summary = "Switches Spaces with Mission Control's ⌃← ⌃→ and ⌃1–9 shortcuts",
  fields = { { "to", "next", choices = { "next", "prev", "1", "2", "3", "4", "5", "6", "7", "8", "9" } } },
  run = pass(function(_, cfg)
    local to = tostring(cfg[1] or "next")
    zwei.key.tap(to == "next" and "ctrl+right" or to == "prev" and "ctrl+left" or ("ctrl+" .. to))
  end) })

local function argv(cfg, ctx)
  local out = {}
  for i, v in ipairs(cfg.args or {}) do out[i] = show(ctx.value(v)) end
  return out
end

K("applescript", { title = "AppleScript", icon = "applescript", group = "Apps", keywords = "osascript automation tell application",
  summary = "Runs AppleScript; Args reach `on run argv`",
  fields = { { "script", "on run argv\n  return item 1 of argv\nend run", type = "text" },
             { "args", { "{input}" }, key = "args", type = "list" } },
  run = function(_, cfg, ctx)
    return assert(zwei.auto.osa(cfg[1] or "", { args = argv(cfg, ctx), fill = ctx.fill(cfg[1]) }))
  end })
K("jxa", { title = "JavaScript for Automation", icon = "curlybraces", group = "Apps", keywords = "jxa osascript javascript js",
  summary = "Runs JXA; `argv` holds Args and the returned value comes back as data",
  fields = { { "script", "return argv[0]", type = "text" }, { "args", { "{input}" }, key = "args", type = "list" } },
  run = function(_, cfg, ctx)
    local v, err = zwei.auto.jxa(cfg[1] or "", { args = argv(cfg, ctx), fill = ctx.fill(cfg[1]) })
    if err then error(err, 0) end
    return v
  end })
K("shortcut", { title = "Run Shortcut", icon = "square.2.layers.3d", group = "Apps", keywords = "shortcuts siri automation",
  summary = "Runs a Shortcut with the input and continues with its output",
  fields = { { "name", "", suggest = "shortcuts" }, { "input", "{input}", key = "input" } },
  run = function(input, cfg, ctx)
    local i = ctx.value(fallback(cfg.input, "{input}"))
    local out, err = zwei.auto.shortcut(ctx.text(cfg[1]), i ~= nil and i ~= "" and show(i) or nil)
    if not out then error(err, 0) end
    return out
  end })
K("keys", { title = "Press Keys", icon = "command", group = "Apps", keywords = "keyboard shortcut chord tap",
  summary = "Presses a key combination", fields = { { "chord", "cmd+v", type = "hotkey" } },
  run = pass(function(_, cfg) zwei.key.tap(cfg[1]) end) })
K("type", { title = "Type Text", icon = "keyboard", group = "Apps", keywords = "keystrokes input typing",
  summary = "Types text into the front app", fields = { { "text", "{input}" } },
  run = pass(function(_, cfg, ctx) zwei.key.type(ctx.text(cfg[1])) end) })
local function clip_options(ctx)
  if privacy[ctx.vars].private then
    return { transient = true, concealed = true, clear = zwei.option.get("passwords.clear_after", 30) }
  end
end

K("paste", { title = "Paste", icon = "doc.on.clipboard", group = "Apps", keywords = "insert clipboard front app",
  summary = "Pastes text into the front app", fields = { { "text", "{input}" } },
  run = pass(function(_, cfg, ctx)
    assert(zwei.clip.paste(ctx.text(cfg[1] or "{input}"), clip_options(ctx)), "Could not paste")
  end) })

function Ctx:_command(node, input)
  local f = rawget(node, "flow")
  if zwei.fs.read(f.path) ~= f.source then error("Workflow changed on disk. Reload Zwei.", 0) end
  f:_call(input, nested(self), node)
end

K("run", { title = "Run Command", icon = "return", group = "Apps", keywords = "zwei command launcher",
  summary = "Runs a Zwei command by name", fields = { { "command", "" } },
  run = pass(function(_, cfg, ctx) assert(require("zwei.pkg")._run_wait(cfg[1], nil, ctx)) end) })

-- App actions from zwei.kit

local function kitlib()
  local ok, k = pcall(require, "zwei.kit")
  return ok and k or nil
end

local function kitmeta()
  local k = kitlib()
  if not k or not k.meta then return {} end
  local ok, m = pcall(k.meta)
  if ok and type(m) == "table" then return m end
  N.report("flow", "app actions unavailable: " .. tostring(m))
  return {}
end

K("action", { title = "App Action", icon = "square.stack.3d.up", group = "Apps", dynamic = "action",
  keywords = "app kit automate integration", summary = "An action from an app kit, such as zwei.kit.music.play",
  fields = { { "action", "", type = "action" } },
  run = function(input, cfg, ctx)
    local fn = cfg[1]
    if type(fn) ~= "function" then error("choose an app action", 0) end
    local p = {}
    for k, v in pairs(cfg) do
      if type(k) == "string" then
        p[k] = ctx.value(v)
      end
    end
    local info = zwei.kit._action(fn)
    local first = info and info.params[1]
    if first and p[first.name] == nil and input ~= nil and type(input) ~= "table" then p[first.name] = input end
    local r = fn(p)
    if r == nil then return input, "out" end
    return r
  end })

-- System

K("shell", { title = "Shell", icon = "terminal", group = "System", keywords = "bash zsh command line terminal script",
  summary = "Runs a shell command; {input|sh} quotes safely",
  fields = { { "command", "echo {input|sh}", type = "text" }, { "each", false, key = "each" } },
  run = function(input, cfg, ctx)
    local function run1(v) return assert(zwei.sh({ "/bin/sh", "-c", expand(cfg[1], v, ctx, cfg) })) end
    if cfg.each and type(input) == "table" then
      local out = {}
      for i, v in ipairs(input) do out[i] = run1(v) end
      return out
    end
    return run1(input)
  end })
K("volume", { title = "Volume", icon = "speaker.wave.2", group = "System", keywords = "sound level loud audio output",
  summary = "Sets the output volume (0–100); outputs the level", fields = { { "level", 50, type = "number" } },
  presets = { { title = "Get Volume", icon = "speaker.wave.1", args = {} } },
  run = function(_, cfg, ctx)
    local v = cfg[1] ~= nil and tonumber(ctx.value(cfg[1])) or nil
    if cfg[1] ~= nil and not (v and v >= 0 and v <= 100) then error("Enter a volume from 0 to 100", 0) end
    local now, err = zwei.audio.volume(v and v / 100 or nil)
    if now == nil then error(err or "Could not read the volume", 0) end
    return math.floor(now * 100 + 0.5)
  end })
K("mute", { title = "Mute", icon = "speaker.slash", group = "System", keywords = "silence sound audio",
  summary = "Mutes, unmutes or toggles; outputs whether muted", fields = { { "mode", "toggle", choices = ONOFF } },
  run = function(_, cfg, ctx) return toggle(ctx.value(cfg[1] or "toggle"), zwei.audio.mute) end })
K("dark", { title = "Dark Mode", icon = "circle.lefthalf.filled", group = "System", keywords = "appearance light theme night",
  summary = "Turns Dark Mode on, off or toggles it; outputs whether it's on", fields = { { "mode", "toggle", choices = ONOFF } },
  run = function(_, cfg, ctx) return toggle(ctx.value(cfg[1] or "toggle"), zwei.sys.dark) end })
K("dnd", { title = "Focus", icon = "moon", group = "System", keywords = "do not disturb dnd focus mode quiet",
  summary = "Turns a Focus on or off through a Shortcut that takes on/off", needs = "shortcut:Set Focus",
  fields = { { "on", true }, { "shortcut", "Set Focus", key = "shortcut", suggest = "shortcuts" },
             { "managed", false, key = "managed", hint = "Only turn off a Focus this workflow enabled" } },
  run = pass(function(_, cfg, ctx)
    if cfg.managed then return require("zwei.flow.focus")(ctx.flow, cfg[1] ~= false, cfg.shortcut) end
    local _, err = zwei.sys.focus(cfg[1] ~= false, cfg.shortcut)
    if err then error(err, 0) end
  end) })
K("brightness", { title = "Brightness", icon = "sun.max", group = "System", keywords = "display screen dim bright",
  summary = "Steps brightness up or down, or sets 0–100", fields = { { "to", "up", hint = "up, down or 0–100" } },
  run = pass(function(_, cfg, ctx)
    local to = ctx.value(cfg[1] or "up")
    if to ~= "up" and to ~= "down" then
      local n = tonumber(to)
      if not (n and n >= 0 and n <= 100) then error("Choose up, down or a brightness from 0 to 100", 0) end
      to = n / 100
    end
    local _, err = zwei.sys.brightness(to)
    if err then error(err, 0) end
  end) })
K("power", { title = "Sleep & Lock", icon = "lock.display", group = "System", keywords = "sleep lock screen saver display off",
  summary = "Locks the screen, sleeps the Mac or the display, or starts the screen saver",
  fields = { { "action", "lock", choices = { "lock", "sleep", "display", "screensaver" } } },
  run = pass(function(_, cfg, ctx)
    local a = ctx.value(cfg[1] or "lock")
    local fn = ({ lock = zwei.sys.lock, sleep = zwei.sys.sleep, display = zwei.sys.displaysleep, screensaver = zwei.sys.screensaver })[a]
    if not fn then error("Choose a power action", 0) end
    local result, err = fn()
    if type(result) == "table" and result.ok == false then err = result.stderr or "Power action failed" end
    if err then error(err, 0) end
  end) })
K("awake", { title = "Keep Awake", icon = "cup.and.saucer", group = "System", keywords = "caffeine prevent sleep amphetamine",
  summary = "Keeps the Mac awake for a while", fields = { { "for", "1h", type = "duration" } },
  run = pass(function(_, cfg, ctx)
    local duration = zwei.time.parse(ctx.value(cfg[1] or "1h"))
    if not duration or duration <= 0 then error("Enter a positive duration", 0) end
    local h, err = zwei.power.hold("system", "Workflow")
    if not h then error(err or "Could not keep the system awake", 0) end
    zwei.timer.after(duration, function() h:release() end)
  end) })
K("wifi", { title = "Wi-Fi", icon = "wifi", group = "System", keywords = "network wireless airport internet",
  summary = "Turns Wi-Fi on, off or toggles; outputs {on, ssid}", fields = { { "mode", "status", choices = ONOFF } },
  run = function(_, cfg, ctx) return toggle(ctx.value(cfg[1] or "status"), zwei.sys.wifi) end })
K("bluetooth", { title = "Bluetooth", icon = "dot.radiowaves.left.and.right", group = "System", keywords = "wireless bt",
  summary = "Turns Bluetooth on, off or toggles", needs = "cli:blueutil", fields = { { "mode", "status", choices = ONOFF } },
  run = function(_, cfg, ctx) return toggle(ctx.value(cfg[1] or "status"), zwei.sys.bluetooth) end })
K("battery", { title = "Battery", icon = "battery.75percent", group = "System", keywords = "power charge level percent",
  summary = "{percent, charging, plugged, minutes}", needs = "hw:battery",
  run = function() return zwei.sys.battery() end })
K("location", { title = "Location", icon = "location", group = "System", keywords = "gps where coordinates latitude",
  summary = "{lat, lon, address}", needs = "cli:CoreLocationCLI",
  run = function()
    local l, err = zwei.sys.location()
    if not l then error(err, 0) end
    return l
  end })
K("sysinfo", { title = "System Info", icon = "desktopcomputer", group = "System", keywords = "macos version model memory host",
  summary = "{os, build, model, chip, memory, host, user}", run = function() return zwei.sys.info() end })
K("media", { title = "Media Control", icon = "playpause", group = "System", keywords = "music play pause next previous spotify",
  summary = "Play, pause, toggle, next or previous in the playing app",
  fields = { { "action", "toggle", choices = { "toggle", "play", "pause", "next", "prev" } } },
  presets = { { title = "Next Track", icon = "forward", args = { "next" } } },
  run = pass(function(_, cfg, ctx)
    local action = ctx.value(cfg[1] or "toggle")
    if not ({ toggle = true, play = true, pause = true, next = true, prev = true })[action] then
      error("Choose play, pause, toggle, next or previous", 0)
    end
    local ok, err = zwei.media[action]()
    if not ok then error(err or "Could not control playback", 0) end
  end) })
K("nowplaying", { title = "Now Playing", icon = "music.note", group = "System", keywords = "song track artist music spotify",
  summary = "{title, artist, album, playing, pos, len, app}", run = function()
    local track, err = zwei.media.now()
    if err then error(err, 0) end
    return track
  end })
K("screenshot", { title = "Screenshot", icon = "camera.viewfinder", group = "System", keywords = "capture screen grab region window",
  summary = "Captures the screen, a window or a region to a file or the clipboard",
  fields = { { "mode", "region", choices = { "region", "window", "screen" } }, { "clip", false, key = "clip" },
             { "path", "", key = "path", type = "path", hint = "a temp file when empty" } },
  run = function(input, cfg, ctx)
    local r, err = zwei.screen.shot { mode = cfg[1], clip = cfg.clip,
                                      path = (cfg.path or "") ~= "" and ctx.text(cfg.path) or nil }
    if err then error(err, 0) end
    if not r then return nil end
    if cfg.clip then return input, "out" end
    return r
  end })
K("ocr", { title = "Recognize Text", icon = "text.viewfinder", group = "System", keywords = "ocr scan read image text vision",
  summary = "Reads the text in an image with the Vision framework", fields = { { "fast", false, key = "fast" } },
  run = function(input, cfg)
    local out, err = zwei.screen.ocr(show(one(input)), { fast = cfg.fast })
    if not out then error(err, 0) end
    return out
  end })

-- Web

K("http", { title = "HTTP Request", icon = "network", group = "Web", keywords = "api rest fetch get post json curl request",
  summary = "Sends a request; JSON parses the response. Fails on 4xx/5xx",
  fields = { { "url", "https://", type = "string" }, { "method", "GET", key = "method", choices = { "GET", "POST", "PUT", "PATCH", "DELETE" } },
             { "headers", {}, key = "headers", type = "map" }, { "body", "", key = "body", type = "text", hint = "JSON of the input when empty" },
             { "json", false, key = "json" } },
  presets = {
    { title = "GET JSON", icon = "arrow.down.circle", args = { "https://api.github.com/zen", { key = "json", value = true } }, keywords = "api fetch" },
    { title = "POST JSON", icon = "arrow.up.circle", args = { "https://", { key = "method", value = "POST" }, { key = "json", value = true } }, keywords = "api send webhook" },
  },
  run = function(input, cfg, ctx)
    local headers = {}
    for k, v in pairs(cfg.headers or {}) do headers[k] = ctx.text(v) end
    local method = cfg.method or "GET"
    local body
    if method ~= "GET" then
      if (cfg.body or "") ~= "" then body = ctx.text(cfg.body)
      elseif type(input) == "table" then body = zwei.json.encode(input)
      elseif input ~= nil then body = show(input) end
      if body and (cfg.json or type(input) == "table") then headers["Content-Type"] = headers["Content-Type"] or "application/json" end
    end
    if cfg.json then headers.Accept = headers.Accept or "application/json" end
    local r, err = zwei.http.request { url = ctx.text(cfg[1]), method = method, headers = headers, body = body }
    if not r then error(err, 0) end
    if r.status >= 400 then error("HTTP " .. r.status .. ": " .. zwei.str.truncate(r.body, 200), 0) end
    if cfg.json then return decoded(r.body) end
    return r.body
  end })
K("download", { title = "Download", icon = "arrow.down.circle", group = "Web", keywords = "save fetch file curl",
  summary = "Downloads the input URL into a folder; outputs the path", fields = { { "to", "~/Downloads", type = "folder" } },
  run = function(input, cfg, ctx)
    local url = show(one(input))
    local parsed = zwei.url.parse(url)
    if not parsed or (parsed.scheme:lower() ~= "https" and parsed.scheme:lower() ~= "http") or parsed.host == "" then
      error("Download needs an HTTP or HTTPS URL", 0)
    end
    local dest = zwei.path.expand(ctx.text(cfg[1] or "~/Downloads"))
    local st = zwei.fs.stat(dest)
    if not st and not cfg[1] then error("Choose an existing download folder", 0) end
    if st and st.dir then
      local name = parsed.path:match("([^/]+)$") or "download"
      if name == "." or name == ".." or name:find("[/\\%c]") then error("Choose a URL with a single filename", 0) end
      dest = zwei.path.join(dest, name)
    end
    if zwei.fs.exists(dest) then error(dest .. " already exists. Choose another download location.", 0) end
    local p, err = zwei.http.download(url, dest, nil, true)
    if not p then error(err, 0) end
    return p
  end })
K("tab", { title = "Browser Tab", icon = "safari", group = "Web", keywords = "url title current page safari chrome arc",
  summary = "{url, title, app} of the front browser's tab", fields = { { "browser", "", key = "browser", hint = "the front one" } },
  run = function(_, cfg)
    local t, err = zwei.auto.tab((cfg.browser or "") ~= "" and cfg.browser or nil)
    if not t then error(err, 0) end
    return t
  end })
K("urlparse", { title = "Parse URL", icon = "link.circle", group = "Web", keywords = "query host path scheme params",
  summary = "{scheme, host, path, query, fragment?}", run = function(input) return (zwei.url.parse(show(input))) end })

-- Output

K("notify", { title = "Notification", icon = "bell", group = "Output", ports = { "out", "click" }, dynamic = "actions",
  keywords = "alert banner notification center actions buttons",
  summary = "Posts a notification; click and each action button continue separately",
  fields = { { "text", "{input}" }, { "title", "", key = "title" }, { "subtitle", "", key = "subtitle" },
             { "sound", false, key = "sound" }, { "actions", {}, key = "actions", type = "list" } },
  run = function(input, cfg, ctx)
    local activation = rawget(ctx.flow, "activation")
    local function clicked(action)
      if activation ~= rawget(ctx.flow, "activation") then return end
      local path = rawget(ctx.flow, "path")
      if path and zwei.fs.read(path) ~= ctx.flow.source then return end
      launch(ctx.flow, nil, function()
        local ok, err = pcall(ctx.follow, ctx, action or "click", input)
        if not ok then report(ctx.flow, privacy[ctx.vars].private and "A private workflow step failed" or err) end
      end)
    end
    local wired = ctx:has("click")
    for _, action in ipairs(cfg.actions or {}) do wired = wired or ctx:has(action) end
    zwei.notify { title = ctx.text((cfg.title or "") ~= "" and cfg.title or ctx.flow.meta.name or "Zwei"),
                  body = ctx.text(cfg[1] or "{input}"), subtitle = (cfg.subtitle or "") ~= "" and ctx.text(cfg.subtitle) or nil,
                  sound = cfg.sound and "default" or nil, actions = cfg.actions and #cfg.actions > 0 and cfg.actions or nil,
                  click = wired and clicked or nil }
    return input, "out"
  end })
K("toast", { title = "Toast", icon = "text.bubble", group = "Output", keywords = "hud message popup",
  summary = "A short message on screen", fields = { { "text", "{input}" } },
  run = pass(function(_, cfg, ctx) zwei.toast(ctx.text(cfg[1] or "{input}")) end) })
K("largetype", { title = "Large Type", icon = "textformat.size", group = "Output", keywords = "big text display fullscreen",
  summary = "Shows text in huge letters", fields = { { "text", "{input}" } },
  run = pass(function(_, cfg, ctx) zwei.largetype(ctx.text(cfg[1] or "{input}")) end) })
K("copy", { title = "Copy", icon = "doc.on.doc", group = "Output", keywords = "clipboard pasteboard set image files",
  summary = "Puts text, files or an image on the clipboard",
  fields = { { "text", "{input}" }, { "as", "text", key = "as", choices = { "text", "files", "image" } } },
  presets = { { title = "Copy Image", icon = "photo", args = { "{input}", { key = "as", value = "image" } }, keywords = "picture png" },
              { title = "Copy Files", icon = "doc.on.doc", args = { "{input}", { key = "as", value = "files" } } } },
  run = pass(function(_, cfg, ctx)
    local text, v = cfg[1] or "{input}", nil
    if cfg.as == "files" then v = { files = paths(ctx.value(text)) }
    elseif cfg.as == "image" then v = { image = zwei.path.expand(show(one(ctx.value(text)))) }
    else v = ctx.text(text) end
    assert(zwei.clip.set(v, clip_options(ctx)), "Could not copy to the clipboard")
  end) })
K("show", { title = "Show Results", icon = "list.bullet.rectangle", group = "Output", keywords = "list display launcher view",
  summary = "Lists the results in the launcher; choosing one copies it", fields = { { "title", "Results" } },
  run = pass(function(input, cfg, ctx)
    local items, opts = {}, clip_options(ctx)
    for i, v in ipairs(list(type(input) == "string" and zwei.str.lines(input) or input)) do
      local s = type(v) == "table" and (v.title or v.name or zwei.json.encode(v)) or tostring(v)
      items[i] = { title = s, text = not opts and s or nil, run = function() zwei.clip.set(s, opts) end }
    end
    zwei.push { title = ctx.text(cfg[1] or "Results"), items = items }
    zwei.show()
  end) })
K("say", { title = "Speak", icon = "waveform", group = "Output", keywords = "voice tts say read aloud",
  summary = "Reads text aloud", fields = { { "text", "{input}" }, { "voice", "", key = "voice", suggest = "voices" } },
  run = pass(function(_, cfg, ctx)
    zwei.audio.say(ctx.text(cfg[1] or "{input}"), { voice = (cfg.voice or "") ~= "" and cfg.voice or nil })
  end) })
K("sound", { title = "Play Sound", icon = "speaker.wave.2", group = "Output", keywords = "beep chime alert audio",
  summary = "Plays a system sound", fields = { { "sound", "Glass", type = "sound", suggest = "sounds" } },
  run = pass(function(_, cfg) zwei.audio.play(cfg[1]) end) })
K("menubar", { title = "Menu Bar Title", icon = "menubar.rectangle", group = "Output", keywords = "status item live indicator",
  summary = "Shows text in the menu bar, updated on every run",
  fields = { { "text", "{input}" }, { "icon", "", key = "icon", type = "symbol" } },
  run = pass(function(_, cfg, ctx)
    local n = ctx.node
    local m = rawget(n, "_menu")
    local title = ctx.text(cfg[1] or "{input}")
    local icon = (cfg.icon or "") ~= "" and cfg.icon or nil
    if m then
      m:set { title = title, icon = icon }
    else
      local f = ctx.flow
      m = zwei.menu.add { title = title, icon = icon, tooltip = f.meta.name,
                          items = { { "Run Again", icon = "symbol:play", run = function() f:_run() end },
                                    { "Hide", icon = "symbol:eye.slash", run = function()
                                      m:remove()
                                      rawset(n, "_menu", nil)
                                    end } } }
      rawset(n, "_menu", m)
    end
  end),
  cleanup = function(n)
    local m = rawget(n, "_menu")
    if m then rawset(n, "_menu", nil) m:remove() end
  end })
K("quicklook", { title = "Quick Look", icon = "eye", group = "Output", keywords = "preview file",
  summary = "Previews the input file", run = pass(function(input) zwei.quicklook(show(one(input))) end) })
K("emit", { title = "Send Event", icon = "dot.radiowaves.right", group = "Output", keywords = "broadcast signal trigger",
  summary = "Sends an event that Event triggers and packages can listen for", fields = { { "event", "my.event" } },
  run = pass(function(input, cfg) zwei.emit(cfg[1], input) end) })
K("log", { title = "Log", icon = "text.alignleft", group = "Output", keywords = "debug print console",
  summary = "Writes to the Zwei log", fields = { { "text", "{input}" } },
  run = pass(function(_, cfg, ctx) zwei.log(ctx.text(cfg[1] or "{input}")) end) })

-- loading

local function workflow_chunk(path, source)
  local text = source:gsub("^\239\187\191", ""):gsub("^#![^\n]*", "")
  return load(text, "@" .. path, "t")
end

local function load_flow(path, source)
  if source == nil then
    local err
    source, err = zwei.fs.read(path)
    if not source then return nil, err end
  end
  local chunk, err = workflow_chunk(path, source)
  if not chunk then return nil, err end
  local ok, f = xpcall(chunk, debug.traceback)
  if not ok then return nil, f end
  if getmetatable(f) ~= Flow then return nil, "a workflow file must return its flow" end
  if type(f.meta) ~= "table" then return nil, "workflow metadata must be a table" end
  f.path, f.source = path, source
  return f
end

function M.dir() return N.paths.config .. "/flows" end

function M.boot(entries)
  for _, e in ipairs(entries or zwei.fs.list(M.dir())) do
    if e.name:match("%.lua$") then M.load(e.path) end
  end
end

-- checking

local function ports_of(k, cfg)
  local out = { err = true }
  for _, p in ipairs(k.ports or { "out" }) do out[p] = true end
  local dyn = k.dynamic and cfg[k.dynamic]
  if type(dyn) == "table" then
    for _, c in ipairs(dyn) do out[tostring(type(c) == "table" and c[1] or c)] = true end
  end
  if k.dynamic == "action" then out.out = true end
  return out
end

---Problems in a flow: unknown blocks, bad arguments, wires from missing outputs.
function M.check(f)
  local out = {}
  local form
  local function bad(node, msg)
    out[#out + 1] = string.format("block %d (%s): %s", rawget(node, "index"), rawget(node, "kind"), msg)
  end
  for _, node in ipairs(f.nodes) do
    local k, cfg = M.kinds[rawget(node, "kind")], rawget(node, "cfg")
    if not k then
      bad(node, "unknown block")
    elseif type(cfg) ~= "table" then
      bad(node, "settings must be a table")
    else
      local function check(fn, v)
        local ok, err = pcall(fn, v)
        if not ok then bad(node, message(err)) end
      end
      if (k.kind == "event" or k.kind == "watch" or k.kind == "link")
         and (type(cfg[1]) ~= "string" or not cfg[1]:find("%S")) then
        bad(node, "missing " .. k.fields[1][1])
      end
      if k.kind == "schedule" then check(interval, cfg)
      elseif k.kind == "at" then check(next_at, cfg)
      elseif k.kind == "hotkey" then
        if cfg[1] ~= nil and type(cfg[1]) ~= "string" then bad(node, "Record a keyboard shortcut") end
        if cfg.app ~= nil and type(cfg.app) ~= "string" then bad(node, "Choose an app")
        elseif cfg.except and not (cfg.app or ""):find("%S") then bad(node, "Choose an app to exclude") end
      elseif k.kind == "designer_form" then
        if form then bad(node, "Use one Designed Form per workflow") end
        form = true
        local tree, err = zwei.designer._check(cfg.design, rawget(f, "source"))
        if not tree then bad(node, err) end
      end
      local pos = 0
      for _, fd in ipairs(k.fields or {}) do
        local v
        if fd.key then v = cfg[fd.key] else
          pos = pos + 1
          v = cfg[pos]
        end
        local templ = not k.trigger and fd.type ~= "expr" and not fd.choices and type(v) == "string" and v:find("{", 1, true)
        if v ~= nil and type(v) ~= "function" and not templ then
          if fd.choices and not zwei.tbl.index(fd.choices, tostring(v)) then
            bad(node, fd[1] .. " must be one of " .. table.concat(fd.choices, ", "))
          elseif fd.type == "number" and tonumber(v) == nil then
            bad(node, fd[1] .. " must be a number")
          elseif type(fd[2]) == "boolean" and type(v) ~= "boolean" then
            bad(node, fd[1] .. " must be true or false")
          elseif (fd.type == "list" or fd.type == "cases" or fd.type == "map") and type(v) ~= "table" then
            bad(node, fd[1] .. " must be a table")
          elseif fd.type == "cases" then
            for _, c in ipairs(v) do
              if type(c) ~= "table" or type(c[1]) ~= "string" or c[1] == "" or c[2] == nil then
                bad(node, "each case needs { name, test }")
              elseif type(c[2]) == "string" and c[2] ~= "" then check(compile, c[2]) end
            end
          elseif fd.type == "expr" and type(v) == "string" and v ~= "" then
            check(compile, v)
          end
        end
      end
      if k.kind == "lua" and type(cfg[1]) ~= "function" then bad(node, "needs a Lua function") end
      if k.dynamic == "action" and type(cfg[1]) ~= "function" then bad(node, "needs an app action such as zwei.kit.music.play") end
      local ports = ports_of(k, cfg)
      for _, e in ipairs(rawget(node, "edges")) do
        if not ports[e.port] then bad(node, "has no output named " .. e.port) end
        local to = M.kinds[rawget(e.to, "kind")]
        if to and (to.trigger or to.passive) then bad(node, "is wired into a " .. (to.trigger and "trigger" or to.title)) end
      end
    end
  end
  return out
end

local function checked_flow(path, source)
  local f, err = load_flow(path, source)
  if not f then return nil, message(err) end
  local ok, problems = pcall(M.check, f)
  if not ok then return nil, message(problems) end
  if #problems > 0 then return nil, problems[1] end
  return f
end

function M.load(path)
  local old = M.flows[path]
  if old then old:_stop() end
  M.flows[path] = nil
  local f, err = checked_flow(path)
  if f and not f.meta.disabled then
    local started, problem = f:_start(true, true)
    if not started then
      f:_stop()
      f, err = nil, problem
    end
  end
  if not f then
    N.report("workflow " .. zwei.path.base(path), err)
    return nil, err
  end
  M.flows[path] = f
  f:_release_emits(true)
  return f
end

function M._save(path, source, draft, publish)
  local f, err = checked_flow(path, source)
  if not f and not draft then return nil, err end

  local old = M.flows[path]
  if old then old:_unregister() end
  local function restore()
    if old and not old.meta.disabled then
      old:_start(false, true)
      -- Restoring a registration is not a new trigger event.
      old:_release_emits(false)
    end
  end
  if f and not f.meta.disabled then
    local started, problem = f:_start(true, true)
    if not started then
      f:_stop()
      restore()
      return nil, problem
    end
  end

  local ok, revision, failure = pcall(publish)
  if not ok then revision, failure = nil, message(revision) end
  if not revision then
    if f then f:_stop() end
    restore()
    return nil, failure
  end
  if old then old:_stop() end
  M.flows[path] = f
  if f then f:_release_emits(true) end
  return revision, err
end

fresh = function(path, source)
  source = source or assert(zwei.fs.read(path))
  local f = M.flows[path]
  if f and f.source == source then
    local issues = M.check(f)
    if #issues > 0 then error(issues[1], 0) end
  else
    local err
    f, err = checked_flow(path, source)
    if not f then error(err, 0) end
  end
  return f
end

function M._run_saved(path, source, input, job)
  local f = fresh(path, source)
  if not job then M.results[path], run_errors[path] = nil, nil end
  f:_run(input, job)
end

-- catalogue for the editor

local function fieldinfo(fd)
  return { name = fd[1], default = fd[2], key = fd.key, type = fd.type, choices = fd.choices, hint = fd.hint,
           suggest = fd.suggest, title = fd.title }
end

local function argjson(a)
  local out = {}
  for _, v in ipairs(a) do
    if type(v) == "table" and (v.key or v.code or v.value ~= nil) then out[#out + 1] = v else out[#out + 1] = { value = v } end
  end
  return out
end

local function needs(spec)
  if not spec.needs then return nil end
  local ok, reason = zwei.has(spec.needs)
  return not ok and (reason or "Unavailable") or nil
end

local function kitpresets()
  local presets, kits = {}, {}
  for _, s in ipairs(kitmeta()) do
    local acts = {}
    for _, a in ipairs(s.actions or {}) do
      local args = { { code = "zwei.kit." .. s.name .. "." .. a.name } }
      local params = {}
      for i, p in ipairs(a.params or {}) do
        params[i] = { name = p.name, title = p.title, type = p.type, default = p.default, choices = p.choices,
                      optional = p.optional, hint = p.hint }
        if not p.optional and p.default == nil and (i > 1 or p.type == "enum" or p.type == "bool") then
          local v = "{input}"
          if p.type == "enum" then v = (p.choices or {})[1] or "" elseif p.type == "bool" then v = true end
          args[#args + 1] = { key = p.name, value = v }
        end
      end
      acts[#acts + 1] = { name = a.name, title = a.title, summary = a.summary, returns = a.returns, list = a.list,
                          params = params }
      presets[#presets + 1] = { title = a.title, icon = s.icon, group = "Apps", sub = s.title, args = args,
                                keywords = table.concat({ s.name, s.title, a.name, a.summary or "" }, " "),
                                summary = a.summary or ("zwei.kit." .. s.name .. "." .. a.name),
                                disabled = not s.available and (s.reason or "Not installed") or nil }
    end
    kits[#kits + 1] = { name = s.name, title = s.title, icon = s.icon, group = s.group, available = s.available,
                        reason = s.reason, actions = acts }
  end
  local ready, rest = {}, {}
  for _, p in ipairs(presets) do
    if p.disabled then rest[#rest + 1] = p else ready[#ready + 1] = p end
  end
  for _, p in ipairs(rest) do ready[#ready + 1] = p end
  return ready, kits
end

local function catalog()
  if M.catalog then return M.catalog end
  local help <const> = require "zwei.flow.help"
  local out = {}
  for _, name in ipairs(M.order) do
    local k = M.kinds[name]
    if not k.hidden then
      local fields = {}
      for i, fd in ipairs(k.fields or {}) do fields[i] = fieldinfo(fd) end
      local presets = {}
      for i, p in ipairs(k.presets or {}) do
        presets[i] = { title = p.title, icon = p.icon or k.icon, group = p.group or k.group, sub = p.sub,
                       keywords = p.keywords, summary = p.summary or k.summary, args = argjson(p.args or {}) }
      end
      local e = { kind = name, title = k.title, icon = k.icon, group = k.group, keywords = k.keywords, summary = k.summary,
                  help = k.help or help[name] or k.summary,
                  trigger = k.trigger or false, passive = k.passive or false, ports = k.ports or { "out" },
                  labels = k.labels, dynamic = k.dynamic, fields = fields, presets = presets, disabled = needs(k) }
      if name == "action" then
        local kp, kits = kitpresets()
        for _, p in ipairs(kp) do presets[#presets + 1] = p end
        e.kits = kits
      end
      out[#out + 1] = e
    end
  end
  local rank = {}
  for i, e in ipairs(out) do rank[e] = i end
  table.sort(out, function(a, b)
    local ga, gb = G[a.group] or 99, G[b.group] or 99
    if ga ~= gb then return ga < gb end
    return rank[a] < rank[b]
  end)
  M.catalog = out
  return out
end

local SUGGEST <const> = {
  sounds = function() return zwei.audio.sounds() end,
  apps = function()
    local out = {}
    for _, a in ipairs(zwei.app.list()) do out[#out + 1] = a.name end
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    return out
  end,
  shortcuts = function() return zwei.auto.shortcuts() end,
  flows = function()
    local out = {}
    for _, e in ipairs(zwei.fs.list(M.dir())) do
      if e.name:match("%.lua$") then out[#out + 1] = zwei.path.stem(e.name) end
    end
    return out
  end,
  voices = function()
    local out = {}
    for line in (zwei.sh { "say", "-v", "?" } or ""):gmatch("[^\n]+") do
      out[#out + 1] = line:match("^(.-)%s%s+%a%a[_-]")
    end
    return out
  end,
  events = function()
    return { "sys.wake", "sys.sleep", "sys.lock", "sys.unlock", "sys.dark", "screen.change", "space.change", "clip.change",
             "app.launch", "app.quit", "app.focus", "zwei.show", "zwei.hide", "zwei.ready" }
  end,
  dates = function() return STAMPS end,
}

local LT <const> = {
  number = "number|string", duration = "string|number", list = "any[]", map = "table<string, any>",
  cases = "{[1]: string, [2]: string|fun(input: any, ctx: zwei.FlowCtx): boolean}[]",
  expr = "string|fun(input: any, ctx: zwei.FlowCtx): any", code = "string|fun(input: any, ctx: zwei.FlowCtx): any",
  action = "fun(p: table?): any",
}

---LuaLS annotations for every block, as the text of a ---@meta file.
function M.types()
  local out = {
    "---@meta", "-- Generated by require(\"zwei.flow\").types()", "",
    "---@class zwei.FlowNode", "---@field [string] zwei.FlowPort an output such as `node.no`, `node.done`, `node.err`", "",
    "---@class zwei.FlowPort", "",
    "---@class zwei.FlowCtx", "---@field vars table<string, any> variables of this run", "---@field flow zwei.Flow",
    "---@field input any", "---@field text fun(s: string, input: any?): string fills in {input}, {var.x}, {input.field|url}",
    "---@field value fun(s: any, input: any?): any like text, but a lone `\"{input}\"` keeps the raw value",
    "local Ctx = {}", "---Runs the blocks wired to an output and returns their result", "---@return any",
    "function Ctx:follow(port, value) end", "---@return boolean", "function Ctx:has(port) end", "---@return any",
    "function Ctx:eval(expr, input) end",
    "---A predicate from a function, an expression, a value to compare, or nil for truthy",
    "---@return fun(x: any): boolean", "function Ctx:test(t) end", "",
    "---@class zwei.Flow", "---@field meta {name: string?, icon: string?, disabled: boolean?}", "local Flow = {}",
    "---Chains blocks left to right; `node.no`, `node.done`, `node.err`… pick another output",
    "---@param ... zwei.FlowNode|zwei.FlowPort", "---@return zwei.Flow", "function Flow:wire(...) end", "",
  }
  local group
  for _, e in ipairs(catalog()) do
    local k = M.kinds[e.kind]
    if k.group ~= group then
      group = k.group
      out[#out + 1] = "-- " .. group
      out[#out + 1] = ""
    end
    local shape, pos = {}, 0
    local required = e.kind == "lua" or e.kind == "action"
    for _, fd in ipairs(k.fields or {}) do
      local t = LT[fd.type or ""]
      if not t then
        if fd.choices then
          local cs = {}
          for i, c in ipairs(fd.choices) do cs[i] = string.format("%q", c) end
          t = table.concat(cs, "|")
        elseif type(fd[2]) == "boolean" then t = "boolean"
        elseif type(fd[2]) == "number" then t = "number|string"
        else t = "string" end
      end
      if required then
        t = t:gsub("^string|", "")
      else
        t = (t:find("|", 1, true) or t:find("^fun")) and ("(" .. t .. ")?") or (t .. "?")
      end
      if fd.key then shape[#shape + 1] = fd.key .. ": " .. t else
        pos = pos + 1
        shape[#shape + 1] = "[" .. pos .. "]: " .. t
      end
    end
    if k.kind == "designer_form" then shape[#shape + 1] = "design: zwei.DesignerNode?" end
    if k.kind == "command" then shape[#shape + 1] = "id: string?" end
    if k.dynamic == "action" then shape[#shape + 1] = "[string]: any" end
    local ports = {}
    for _, p in ipairs(k.ports or { "out" }) do
      if p ~= "out" then ports[#ports + 1] = "`." .. p .. "`" .. ((k.labels and k.labels[p]) and (" (" .. k.labels[p] .. ")") or "") end
    end
    if k.dynamic and k.dynamic ~= "action" then ports[#ports + 1] = "one per " .. k.dynamic .. " entry" end
    out[#out + 1] = "---" .. e.title .. ": " .. (k.summary or "") .. (#ports > 0 and (". Outputs: " .. table.concat(ports, ", ")) or "")
    out[#out + 1] = "---@param cfg {" .. table.concat(shape, ", ") .. "}" .. (required and "" or "?")
    out[#out + 1] = "---@return zwei.FlowNode"
    out[#out + 1] = "function Flow:" .. e.kind .. "(cfg) end"
    out[#out + 1] = ""
  end
  for _, l in ipairs {
    "---@class zwei.flowlib", "local M = {}", "---@param meta {name: string, icon: string?, disabled: boolean?}",
    "---@return zwei.Flow", "function M.new(meta) end",
    "---Defines a block kind for flows and the editor",
    "---@param name string",
    "---@param spec {title: string, icon: string, group: string, keywords: string?, summary: string?, help: string?, fields: table[]?, ports: string[]?, labels: table<string, string>?, run: (fun(input: any, cfg: table, ctx: zwei.FlowCtx): any, (string|false)?)?, start: fun(cfg: table, emit: fun(value: any)): fun()?}",
    "function M.kind(name, spec) end",
    "---@param f zwei.Flow", "---@return string[] problems", "function M.check(f) end",
    "return M",
  } do out[#out + 1] = l end
  return table.concat(out, "\n") .. "\n"
end

zwei._rpc["flow.kinds"] = function(a)
  if a and a.refresh then M.catalog = nil end
  return catalog()
end

zwei._rpc["flow.groups"] = function()
  local out = {}
  for i, g in ipairs(M.groups) do out[i] = { name = g[1], icon = g[2] } end
  return out
end

zwei._rpc["flow.suggest"] = function(a)
  local fn = SUGGEST[(a or {}).name or ""]
  if not fn then return {} end
  local ok, r = pcall(fn)
  return ok and r or {}
end

zwei._rpc["flow.check"] = function(a)
  if a and a.source ~= nil then
    if type(a.source) ~= "string" then return { "Workflow source must be text" } end
    local _, err = workflow_chunk(type(a.path) == "string" and a.path or "Workflow", a.source)
    return err and { err } or {}
  end
  if not a or type(a.path) ~= "string" or a.path == "" then return { "Choose a workflow file" } end
  return zwei._rpc["flow.validate"](a)
end

zwei._rpc["flow.validate"] = function(a)
  local f, err = load_flow(a.path, a.source)
  if not f then return { message(err) } end
  return M.check(f)
end

zwei._rpc["flow.busy"] = function() return M.busy end
zwei._rpc["flow.run_error"] = function(a) return run_errors[(a or {}).path or ""] end
zwei._rpc["flow.result"] = function(a) return plain(M.results[(a or {}).path or ""]) end

zwei._rpc["flow.reload"] = function(a)
  if not zwei.fs.exists(a.path) then
    local old = M.flows[a.path]
    if old then old:_stop() end
    M.flows[a.path] = nil
    return {}
  end
  local _, err = M.load(a.path)
  return { error = err and tostring(err):match("^[^\n]*") or nil }
end
---Run the workflow file at `path` with optional `input`.
function M.run(path, input)
  if type(path) ~= "string" or path == "" then error("Choose a workflow file", 0) end
  M._run_saved(path, nil, input)
end
zwei._rpc["flow.run"] = function(a) M.run(a and a.path, a and a.input) end
local jobs <const> = {}

local function status(job, release)
  local running = job.pending > 0
  if running then
    return { id = job.id, running = true, events = release and job.events or nil, truncated = job.truncated }
  end
  jobs[job.id] = nil
  if job.timer then N.timer_cancel(job.timer) end
  local events, result = job.events, job.result
  job.events, job.result = nil, nil
  return { id = job.id, running = running, result = plain(result), error = job.error,
           events = events, truncated = job.truncated }
end

zwei._rpc["flow.execute"] = function(a)
  local id = zwei.str.uuid()
  local job = { id = id, path = a.path, pending = 0, tasks = {}, events = a.trace and {} or nil }
  if type(a.source) ~= "string" then error("Supply the workflow source", 0) end
  M._run_saved(a.path, a.source, a.input, job)
  if job.pending > 0 then
    jobs[id] = job
    job.timer = N.timer(180, false, function() jobs[id], job.events = nil, nil end)
  end
  return status(job)
end

zwei._rpc["flow.poll"] = function(a)
  local job = assert(jobs[a.id], "Workflow run expired or Zwei reloaded")
  if a.cancel then
    for t in pairs(job.tasks) do t:cancel() end
  end
  return status(job, a.release)
end

zwei._rpc["flow.trace"] = function(a)
  M.tracing = a.on and true or false
  tracing = M.tracing and { path = a.path, source = a.source } or nil
end
---Workflow files in the workflows folder: `{path, name, icon, disabled, broken}`.
function M.list()
  local out = {}
  for _, e in ipairs(zwei.fs.list(M.dir())) do
    if e.name:match("%.lua$") then
      local f = M.flows[e.path]
      out[#out + 1] = { path = e.path, name = f and f.meta.name or zwei.path.stem(e.name),
                        icon = f and f.meta.icon or "point.3.connected.trianglepath.dotted",
                        disabled = f and f.meta.disabled or false, broken = f == nil }
    end
  end
  return out
end
zwei._rpc["flow.list"] = M.list

---Stop every loaded workflow's triggers.
function M.stop_all()
  for path, f in pairs(M.flows) do
    f:_stop()
    M.flows[path] = nil
  end
end

return M
