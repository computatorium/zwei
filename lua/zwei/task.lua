local N <const> = _zwei_native

local M = { resumes = 0 }
local Task = {}
Task.__index = Task

local tasks <const> = setmetatable({}, { __mode = "k" })

local function cancel_children(t)
  if t.children then
    for child in pairs(t.children) do child:cancel() end
    t.children = nil
  end
end

local function settle(t, ok, ...)
  if coroutine.status(t.co) ~= "dead" then return end
  t.finished = true
  if t.parent then
    if t.parent.children then t.parent.children[t] = nil end
    t.parent = nil
  end
  cancel_children(t)
  if ok then
    t.result = table.pack(...)
  else
    t.err = ...
    if not t.cancelled and #t.waiters == 0 then
      local trace = debug.traceback(t.co, tostring(t.err))
      if not t.act then N.report(t.owner, trace)
      elseif t.starting then t.trace = trace
      else M.fail(t.owner, t.err, trace) end
    end
  end
  if t.on_done then t.on_done() t.on_done = nil end
  for _, w in ipairs(t.waiters) do w() end
  t.waiters = {}
end

local function reset_owner(owner, ...)
  N.owner(owner)
  return ...
end

local function with_owner(t, fn, ...)
  local owner = N.owner()
  if owner ~= t.owner then N.owner(t.owner) end
  return reset_owner(owner, fn(...))
end

local function step(t, ...)
  settle(t, with_owner(t, coroutine.resume, t.co, ...))
end

local function launch(parent, act, fn, ...)
  local t = setmetatable({ co = coroutine.create(fn), waiters = {}, owner = N.owner(), parent = parent,
                           act = act, starting = act }, Task)
  if parent then
    parent.children = parent.children or {}
    parent.children[t] = true
  end
  tasks[t.co] = t
  step(t, ...)
  t.starting = nil
  return t
end

function M.go(fn, ...) return launch(nil, false, fn, ...) end
function M.child(fn, ...) return launch(M.current(), false, fn, ...) end

---The message of an error without `file:line:` positions, and whether it had one (a bug, not a `zwei.fail`).
function M.plain(err)
  local s = tostring(err)
  s = s:match("^(.-)\nstack traceback:") or s
  local bug = false
  while true do
    local rest = s:match('^%[string ".-"%]:%d+: (.*)$') or s:match("^[^%s:]+:%d+: (.*)$")
    if not rest then break end
    s, bug = rest, true
  end
  return s, bug
end

function M.fail(owner, err, trace)
  if select(2, M.plain(err)) then N.report(owner, trace) end
end

---Runs an action: an error shows as a toast, and only bugs go to problems.
function M.act(fn, ...)
  local t = launch(nil, true, fn, ...)
  if t.trace then M.fail(t.owner, t.err, t.trace) t.trace = nil end
  return t
end

function M.current()
  local co, main = coroutine.running()
  if not main then return tasks[co] end
end

local scope <const> = { __close = function(s)
  if s.task then s.task.owner = s.previous end
  N.owner(s.previous)
end }

function M.bind(fn, owner)
  if type(fn) ~= "function" then return fn end
  owner = owner or N.owner()
  if not owner then return fn end
  return function(...)
    local previous = N.owner()
    if previous == owner then return fn(...) end
    local t = M.current()
    local restore <close> = setmetatable({ task = t, previous = previous }, scope)
    if t then t.owner = owner end
    N.owner(owner)
    return fn(...)
  end
end

function M.suspend(start)
  local co, main = coroutine.running()
  local t = not main and tasks[co]
  if not t then
    error("can't wait here: wrap the call in zwei.go(function() ... end)", 3)
  end
  if t.cancelled then error("cancelled", 0) end
  local early, waiting
  t.abort = start(function(...)
    if early or t.finished or t.cancelled then return end
    if waiting then
      M.resumes = M.resumes + 1
      waiting = false
      t.abort = nil
      step(t, ...)
    else
      early = table.pack(...)
    end
  end)
  if early then
    t.abort = nil
    return table.unpack(early, 1, early.n)
  end
  waiting = true
  return coroutine.yield()
end

function M.call(start, cb)
  if cb then return { cancel = start(M.tasked(cb)) or function() end } end
  return M.suspend(start)
end

function M.wait(secs)
  return M.suspend(function(done)
    local id = N.timer(secs, false, done)
    return function() N.timer_cancel(id) end
  end)
end

---Calls `fn(..., done)` and yields until `done(...)`; a function `fn` returns is called if the task is cancelled.
function M.await(fn, ...)
  local args = table.pack(...)
  return M.suspend(function(done)
    args[args.n + 1] = done
    local cancel = fn(table.unpack(args, 1, args.n + 1))
    if type(cancel) == "function" then return cancel end
  end)
end

function Task:done() return self.finished == true end

function Task:cancel()
  if self.finished or self.cancelled then return end
  self.cancelled = true
  if self.abort then with_owner(self, pcall, self.abort) end
  self.abort = nil
  cancel_children(self)
  if coroutine.status(self.co) == "suspended" then with_owner(self, coroutine.close, self.co) end
  settle(self, false, "cancelled")
end

function Task:join()
  if not self.finished then
    M.suspend(function(done) self.waiters[#self.waiters + 1] = done end)
  end
  if self.err then return nil, self.err end
  return table.unpack(self.result, 1, self.result.n)
end

local function as_task(v)
  return getmetatable(v) == Task and v or M.child(v)
end

function M.all(list)
  local out, errs = {}, {}
  local ts = {}
  for i, v in ipairs(list) do ts[i] = as_task(v) end
  for i, t in ipairs(ts) do
    local v, err = t:join()
    out[i] = v
    if t.err then errs[i] = t.err end
  end
  return out, next(errs) and errs or nil
end

function M.race(list)
  assert(#list > 0, "race needs at least one task")
  local ts = {}
  for i, v in ipairs(list) do ts[i] = as_task(v) end
  local winner = M.suspend(function(done)
    for i, t in ipairs(ts) do
      if t.finished then done(i) return end
      t.waiters[#t.waiters + 1] = function() done(i) end
    end
  end)
  for i, t in ipairs(ts) do if i ~= winner then t:cancel() end end
  return ts[winner]:join(), winner
end

function M.timeout(secs, fn, ...)
  local work = M.child(fn, ...)
  local clock = M.child(M.wait, secs)
  local _, which = M.race { work, clock }
  if which == 2 then return nil, "timeout" end
  return work:join()
end

function M.tasked(fn, act)
  fn = M.bind(fn)
  return fn and function(...) return (act and M.act or M.go)(fn, ...) end
end

local running <const> = {}

function M.run(fn, ...)
  local t = launch(nil, true, fn, ...)
  if not t.finished then return false end
  if t.trace then
    local msg, bug = M.plain(t.err)
    if bug then N.report(t.owner, t.trace) end
    return true, false, msg
  end
  return true, table.unpack(t.result, 1, t.result.n)
end

local AUTOMATION <const> = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

---A source's error as one disabled row; Automation errors offer to open the setting.
function M.error_row(err, owner)
  local msg, bug = M.plain(err)
  if bug then N.report(owner or "source", tostring(err)) end
  local row = { title = msg, icon = "symbol:exclamationmark.triangle", disabled = msg }
  if msg:find("Automation", 1, true) then
    row.action, row.fix = "Open Automation Settings", function() zwei.open(AUTOMATION) end
  end
  return row
end

local traceback <const> = debug and debug.traceback or tostring

local function guarded(fn, ...)
  local ok, r = xpcall(fn, traceback, ...)
  if ok then return r end
  local t = M.current()
  if t and t.cancelled then error(r, 0) end
  return { M.error_row(r, t and t.owner) }
end

function M.items(fn, set)
  M.go(function()
    local r = guarded(fn)
    set(type(r) == "table" and r or {})
  end)
end

function M.query(fn, text, ctx)
  local key <const> = ctx._client .. ":" .. ctx._source_uid
  local prev = running[key]
  if prev then prev:cancel() end
  local t <const> = M.go(function()
    local r = guarded(fn, text, ctx)
    if type(r) == "table" then ctx.set(r) end
  end)
  if not t.finished then
    running[key] = t
    t.on_done = function() if running[key] == t then running[key] = nil end end
  end
end

function M.cancel_query(uid, client)
  for slot = client or 0, client or 1 do
    local t = running[slot .. ":" .. uid]
    if t then t:cancel() end
  end
end

return M
