local N <const> = _zwei_native
local task <const> = zwei._task

local M = { which = N.which, path = N.path }
local Proc = {}
Proc.__index = Proc

function M.run(cmd, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  return task.call(function(done)
    local id = N.proc_run(cmd, opts or {}, done)
    return function() N.proc_kill(id) end
  end, cb)
end

function M.sh(cmd, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  local function finish(r)
    if r.ok then return (r.stdout:gsub("%s+$", "")) end
    local err = r.stderr:gsub("%s+$", "")
    return nil, err ~= "" and err or ("exit " .. r.code)
  end
  if cb then return M.run(cmd, opts, function(r) cb(finish(r)) end) end
  if not task.current() then return finish(N.proc_run_sync(cmd, opts or {})) end
  return finish(M.run(cmd, opts))
end

function M.spawn(cmd, opts)
  opts = opts or {}
  local p = setmetatable({}, Proc)
  local on_out, on_err, on_exit = task.tasked(opts.on_out), task.tasked(opts.on_err), task.tasked(opts.on_exit)
  p.id, p.pid = N.proc_spawn(cmd, opts, function(kind, data)
    if kind == "out" and on_out then on_out(data)
    elseif kind == "err" and on_err then on_err(data)
    elseif kind == "exit" then
      p.code = data
      if on_exit then on_exit(data) end
    end
  end)
  return p
end

function Proc:write(s) return N.proc_write(self.id, s) end
function Proc:kill(sig) return N.proc_kill(self.id, sig) end

function M.list()
  local out = {}
  local r = N.proc_run_sync({ "ps", "-axo", "pid=,pcpu=,rss=,comm=" }, {})
  for pid, cpu, rss, comm in r.stdout:gmatch("%s*(%d+)%s+([%d.]+)%s+(%d+)%s+([^\n]+)") do
    out[#out + 1] = { pid = tonumber(pid), cpu = tonumber(cpu), mem = tonumber(rss) * 1024,
                      name = comm:match("([^/]+)$") or comm, path = comm }
  end
  return out
end

zwei.sh = M.sh

return M
