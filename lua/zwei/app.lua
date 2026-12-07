local N <const> = _zwei_native
local task <const> = zwei._task

local M = {}
local App = {}
App.__index = function(a, k)
  if k == "running" then return N.host("app.running.one", { id = a.id, path = a.path }) ~= nil end
  if k == "icon" then return "app:" .. (a.path or "") end
  return App[k]
end

local function wrap(t)
  if not t then return nil end
  return setmetatable(t, App)
end

local installed, gen

function M.list(refresh)
  if refresh then N.apps_rescan() end
  local list, g = N.apps_list(gen)
  if list then
    installed, gen = {}, g
    for i, a in ipairs(list) do installed[i] = wrap(a) end
  end
  return installed
end

function M.running()
  local out = {}
  for i, a in ipairs(N.host("app.running", {}) or {}) do out[i] = wrap(a) end
  return out
end

function M.front() return wrap(N.host("app.front", {})) end

function M.find(q)
  local want = q:lower()
  for _, a in ipairs(M.running()) do
    if a.id == q or (a.name or ""):lower() == want then return a end
  end
  for _, a in ipairs(M.list()) do
    if a.name:lower() == want or a.path == q then return a end
  end
  local path = N.host("app.path", { id = q })
  if path then return wrap { name = zwei.path.stem(path), path = path, id = q } end
end

function M.open(target, o, cb)
  if type(o) == "function" then cb, o = o, nil end
  o = o or {}
  return task.call(function(done)
    N.host_async("app.open", { target = target, files = o.files, hide = o.hide, new = o.new, args = o.args }, function(r)
      if type(r) == "table" and r.error then done(nil, r.error) else done(wrap(r)) end
    end)
  end, cb)
end

local function identity(a)
  return { pid = a.pid, id = a.id, bundle_path = a.path, _started = a._started }
end

local function op(name)
  return function(a, arg)
    local args = identity(a)
    args.arg = arg
    return N.host("app." .. name, args)
  end
end

App.quit = op("quit")
App.hide = op("hide")
App.show = op("show")
App.focus = op("focus")
App.menu = function(a) return N.host("app.menu", identity(a)) or {} end
App.click = function(a, path)
  local args = identity(a)
  args.path = path
  return N.host("app.click", args)
end
App.windows = function(a)
  local pid = N.host("app.running.one", { id = a.id, path = a.path, pid = a.pid, _started = a._started })
  return pid and zwei.win.list { pid = pid } or {}
end
App.reveal = function(a) zwei.open(a.path, { reveal = true }) end

M.wrap = wrap

return M
