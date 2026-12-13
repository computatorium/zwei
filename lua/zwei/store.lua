local N <const> = _zwei_native
local task <const> = zwei._task

local open <const> = {}
local dirty <const> = {}
local pending
local disk <const>, memory <const> = { flights = {}, keep = 30 * 86400, limit = 256 }, { flights = {}, keep = 60, limit = 64 }
local mem <const> = {}

local function file(ns) return N.paths.store .. "/" .. ns .. ".json" end

local function flush(all)
  if pending then N.timer_cancel(pending) end
  pending = nil
  for ns, st in pairs(open) do
    if dirty[ns] or all then
      local ok, text = pcall(N.json_encode, st.data)
      if not ok then
        N.report("store " .. ns, tostring(text))
      elseif text ~= st.saved then
        N.store_write(file(ns), text, "store " .. ns)
        st.saved = text
      end
    end
    dirty[ns] = nil
  end
end

local function touch(ns)
  dirty[ns] = true
  if not pending then pending = N.timer(1, false, flush) end
end

local M = {}

local function fill(data, defaults)
  for k, v in pairs(defaults or {}) do
    if data[k] == nil then data[k] = type(v) == "table" and zwei.tbl.copy(v, true) or v end
  end
end

local function get(ns, defaults)
  ns = ns or N.owner() or "user"
  local s = open[ns]
  if s then
    fill(s.data, defaults)
    return s.proxy
  end
  local raw = N.fs_read(file(ns))
  local data, err = {}, nil
  if raw then data, err = zwei.json.decode(raw) end
  if err then
    N.fs_move(file(ns), file(ns) .. ".corrupt")
    N.report("store " .. ns, "unreadable data moved aside: " .. tostring(err))
    data = {}
  end
  s = { data = type(data) == "table" and data or {} }
  s.saved = raw and not err and N.json_encode(s.data) or nil
  fill(s.data, defaults)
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

---Writes every open namespace that changed, nested changes included.
function M.flush() flush(true) end

---Empty a namespace, keeping a copy of the old file as `<ns>.json.bak`.
function M.clear(ns)
  ns = ns or N.owner() or "user"
  local s = open[ns]
  N.store_sync()
  if N.fs_exists(file(ns)) then
    local ok, err = N.fs_move(file(ns), file(ns) .. ".bak")
    if not ok then error(err, 0) end
  end
  if s then
    for k in pairs(s.data) do s.data[k] = nil end
    s.saved, dirty[ns] = "{}", nil
  end
  if ns == "cache" then
    for k in pairs(mem) do mem[k] = nil end
    disk.flights, memory.flights, disk.flushed = {}, {}, nil
  end
end

local used <const> = setmetatable({}, { __mode = "k" })
local sequence = 0
local function recent(entry)
  sequence = sequence + 1
  used[entry] = sequence
end

local function prune(box, policy, now)
  local count, oldest, stamp = 0, nil, math.huge
  for k, e in pairs(box) do
    if type(e) ~= "table" or type(e.at) ~= "number" or now - e.at > (tonumber(e.ttl) or 0) + policy.keep then
      box[k] = nil
    else
      count = count + 1
      local t = used[e] or (e.at - now)
      if t < stamp then oldest, stamp = k, t end
    end
  end
  if count > policy.limit then
    box[oldest] = nil
    if count > policy.limit + 1 then
      local keys = {}
      for k in pairs(box) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b) return box[a].at > box[b].at end)
      for i = policy.limit + 1, #keys do box[keys[i]] = nil end
    end
  end
  policy.flushed = now
end

local function refill(box, policy, key, ttl, fn)
  local flights = policy.flights
  local waiters = {}
  flights[key] = waiters
  local _ <close> = setmetatable({}, { __close = function()
    if flights[key] ~= waiters then return end
    flights[key] = nil
    for _, w in ipairs(waiters) do w(nil, "cancelled") end
  end })
  local ok, v, err = pcall(fn)
  if not ok then v, err = nil, task.plain(v) end
  if v ~= nil and flights == policy.flights then
    local now = os.time()
    local e = { at = now, ttl = ttl, value = v }
    recent(e)
    box[key] = e
    prune(box, policy, now)
  end
  flights[key] = nil
  for _, w in ipairs(waiters) do w(v, err) end
  return v, err
end

---What `cache` holds for `key` (expired or not) and when it was stored; never calls anything.
function M.peek(key, o)
  local e = (o and o.mem and mem or get("cache"))[key]
  if type(e) == "table" then return e.value, e.at end
end

---`fn()`'s value, cached for `ttl` seconds. Concurrent callers share one call. `stale` returns an expired value
---at once and refreshes it in the background; `mem` keeps it out of the disk cache. Errors return nil, err.
function M.cache(key, ttl, fn, o)
  o = o or {}
  local now = os.time()
  local box, policy = o.mem and mem or get("cache"), o.mem and memory or disk
  if not policy.flushed or now - policy.flushed > policy.keep then prune(box, policy, now) end
  local hit = box[key]
  if hit then recent(hit) end
  if hit and now - hit.at < ttl then return hit.value end
  local flight = policy.flights[key]
  if hit and o.stale then
    if not flight then task.go(refill, box, policy, key, ttl, fn) end
    return hit.value
  end
  if flight and task.current() then
    return task.suspend(function(done) flight[#flight + 1] = done end)
  end
  return refill(box, policy, key, ttl, fn)
end

local function quoted(s) return '"' .. s:gsub('[\\"]', "\\%0") .. '"' end

-- In a task the CLI waits on `security` without blocking; elsewhere it has to block.
local function security(argv, o)
  if task.current() then return zwei.proc.run(argv, o) end
  return N.proc_run_sync(argv, o)
end

local function keychain(service, key, value)
  if not zwei.headless then
    local args <const> = { service = service, account = key, value = value }
    local r <const> = zwei.win._host(value == nil and "kc.get" or "kc.set", args)
    if value == nil then return r end
    return r == true
  end
  if value == nil then
    local r = security({ "security", "find-generic-password", "-s", service, "-a", key, "-w" }, { timeout = 30 })
    return r.ok and (r.stdout:gsub("\n$", "")) or nil
  end
  if tostring(value):find("[\r\n]") then return false end
  local cmd = "add-generic-password -U -s " .. quoted(service) .. " -a " .. quoted(key) .. " -w " .. quoted(tostring(value))
  local r = security({ "security", "-i" }, { stdin = cmd .. "\n", timeout = 30 })
  return r.ok and r.stderr == ""
end

local secrets <const> = {}

-- The secret never goes on a command line: the app uses the Security framework, the CLI pipes to `security -i`.
---Read (no value) or save a Keychain secret for this package, or for `o.ns` (`"kit"` is shared by kits).
---Found secrets are cached for the session, so the Keychain is asked (and may prompt) once.
function M.secret(key, value, o)
  local service = "zwei." .. (o and o.ns or N.owner() or "user")
  local id = service .. "\0" .. key
  if value == nil then
    local hit = secrets[id] or keychain(service, key)
    secrets[id] = hit
    return hit
  end
  local r = keychain(service, key, value)
  secrets[id] = nil
  zwei.has.reset("secret")
  return r
end

zwei.on("zwei.quit", M.flush)

return setmetatable(M, { __call = function(_, ns, defaults) return get(ns, defaults) end })
