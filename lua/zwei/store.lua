local N <const> = _zwei_native

local open <const> = {}
local dirty <const> = {}
local pending

local function file(ns) return N.paths.store .. "/" .. ns .. ".json" end

local function flush()
  if pending then N.timer_cancel(pending) end
  pending = nil
  for ns in pairs(dirty) do
    dirty[ns] = nil
    N.store_write(file(ns), open[ns].data, "store " .. ns)
  end
end

local function touch(ns)
  dirty[ns] = true
  if not pending then pending = N.timer(1, false, flush) end
end

local M = {}

local function get(ns)
  ns = ns or N.owner() or "user"
  local s = open[ns]
  if s then return s.proxy end
  local raw = N.fs_read(file(ns))
  local data, err = {}, nil
  if raw then data, err = N.json_decode(raw) end
  if err then
    N.fs_move(file(ns), file(ns) .. ".corrupt")
    N.report("store " .. ns, "unreadable data moved aside: " .. tostring(err))
    data = {}
  end
  s = { data = type(data) == "table" and data or {} }
  s.proxy = setmetatable({}, {
    __index = s.data,
    __newindex = function(_, k, v)
      s.data[k] = v
      touch(ns)
    end,
    __pairs = function() return next, s.data end,
    __len = function() return #s.data end,
    __name = ns,
  })
  open[ns] = s
  return s.proxy
end

function M.save(proxy)
  for ns, s in pairs(open) do
    if s.proxy == proxy then return touch(ns) end
  end
end

function M.flush() if next(dirty) then flush() end end

function M.cache(key, ttl, fn)
  local c = get("cache")
  local hit = c[key]
  if hit and os.time() - hit.at < ttl then return hit.value end
  local value = fn()
  if value ~= nil then c[key] = { at = os.time(), value = value } end
  return value
end

local function quoted(s) return '"' .. s:gsub('[\\"]', "\\%0") .. '"' end

-- The secret never goes on a command line: the app uses the Security framework, the CLI pipes to `security -i`.
function M.secret(key, value)
  local service = "zwei." .. (N.owner() or "user")
  if not zwei.headless then
    if value == nil then return N.host("kc.get", { service = service, account = key }) end
    return N.host("kc.set", { service = service, account = key, value = value }) == true
  end
  if value == nil then
    local r = N.proc_run_sync({ "security", "find-generic-password", "-s", service, "-a", key, "-w" }, {})
    return r.ok and (r.stdout:gsub("\n$", "")) or nil
  end
  if tostring(value):find("[\r\n]") then return false end
  local cmd = "add-generic-password -U -s " .. quoted(service) .. " -a " .. quoted(key) .. " -w " .. quoted(tostring(value))
  local r = N.proc_run_sync({ "security", "-i" }, { stdin = cmd .. "\n" })
  return r.ok and r.stderr == ""
end

zwei.on("zwei.quit", M.flush)

return setmetatable(M, { __call = function(_, ns) return get(ns) end })
