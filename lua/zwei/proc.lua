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

---stdout, or nil and the error; `check = true` raises instead.
function M.sh(cmd, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  local check = opts and opts.check
  local function finish(r)
    if r.ok then return r.stdout:match("^.*%S") or "" end
    local err = r.stderr:match("^.*%S") or ""
    err = err ~= "" and err or ("exit " .. r.code)
    if check then error(err, 0) end
    return nil, err
  end
  if cb then return M.run(cmd, opts, function(r) cb(finish(r)) end) end
  if not task.current() then return finish(N.proc_run_sync(cmd, opts or {})) end
  return finish(M.run(cmd, opts))
end

---Decoded JSON stdout (`lines = true`: one value per line); nil, err on failure; `check` raises.
function M.json(cmd, opts)
  opts = opts or {}
  local out, err = M.sh(cmd, opts)
  local v
  if out and opts.lines then
    v = {}
    for line in out:gmatch("[^\r\n]+") do
      v[#v + 1], err = zwei.json.decode(line)
      if err then break end
    end
  elseif out then
    if out == "" then return nil end
    v, err = zwei.json.decode(out)
  end
  if out and err then err = "unreadable output from " .. (type(cmd) == "table" and cmd[1] or cmd) .. ": " .. err end
  if err and opts.check then error(err, 0) end
  if err then return nil, err end
  return v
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

---Processes by CPU use, busiest first; at most `n`.
function M.top(n)
  local list = M.list()
  table.sort(list, function(a, b) return a.cpu > b.cpu end)
  if n then for i = #list, n + 1, -1 do list[i] = nil end end
  return list
end

---Quit a process by pid (`force` sends SIGKILL). True, or nil and why.
function M.kill(pid, force)
  local r = M.run(force and { "kill", "-9", tostring(pid) } or { "kill", tostring(pid) })
  if r.ok then return true end
  return nil, "It may belong to another user or to macOS"
end

zwei.sh = M.sh

return M
