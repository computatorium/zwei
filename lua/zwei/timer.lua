local N <const> = _zwei_native
local task <const> = zwei._task

local M = {}
local Timer = {}
Timer.__index = Timer

local function start(secs, every, fn)
  local t = setmetatable({ secs = secs, every = every, fn = fn }, Timer)
  t.id = N.timer(secs, every, task.tasked(fn))
  return t
end

function M.after(secs, fn) return start(secs, false, fn) end
function M.every(secs, fn) return start(secs, true, fn) end

function Timer:stop()
  if self.id then N.timer_cancel(self.id) end
  self.id = nil
end

function Timer:reset(secs)
  self:stop()
  self.secs = secs or self.secs
  self.id = N.timer(self.secs, self.every, task.tasked(self.fn))
end

function M.debounce(secs, fn)
  local t
  return function(...)
    local args = table.pack(...)
    if t then t:stop() end
    t = M.after(secs, function()
      t = nil
      fn(table.unpack(args, 1, args.n))
    end)
  end
end

function M.throttle(secs, fn)
  local last = -math.huge
  return function(...)
    local now = N.now()
    if now - last >= secs then
      last = now
      return fn(...)
    end
  end
end

return M
