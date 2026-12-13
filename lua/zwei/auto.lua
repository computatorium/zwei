local N <const> = _zwei_native

local M = {}

-- osascript's error text without its position and number; error -1743 (Automation denied) says how to fix it.
local function clean(err)
  err = tostring(err or "failed"):gsub("^%d+:%d+: ", ""):gsub("^execution error: ", "")
  if err:find("%-1743") then
    return "Zwei isn't allowed to control this app: allow it in Privacy & Security › Automation"
  end
  return (err:gsub("%s*%(%-?%d+%)$", ""))
end
M.clean = clean

local function opts(o)
  if type(o) ~= "table" then return {} end
  if o[1] ~= nil then return { args = o } end
  return o
end

local function argv(o)
  local out = {}
  local args = o.args or {}
  for i = 1, args.n or #args do out[i] = args[i] == nil and "" or tostring(args[i]) end
  return out
end

local function result(out, err, o)
  if out then return out end
  err = clean(err)
  if o.check then error(err, 0) end
  return nil, err
end

---Run AppleScript (or JXA with `lang = "js"`); `args` reach `on run argv`. nil, err on failure; `check` raises.
function M.osa(script, o, cb)
  if type(o) == "function" then cb, o = o, nil end
  o = opts(o)
  local cmd = { "osascript" }
  if o.lang == "js" then cmd[2], cmd[3] = "-l", "JavaScript" end
  cmd[#cmd + 1] = "-"
  for _, a in ipairs(argv(o)) do cmd[#cmd + 1] = a end
  local run = { stdin = script, timeout = o.timeout or 30 }
  if cb then return zwei.proc.sh(cmd, run, function(out, err) cb(result(out, err, {})) end) end
  local out, err = zwei.proc.sh(cmd, run)
  return result(out, err, o)
end

---Run a JXA function body and decode what it returns.
function M.jxa(script, o, cb)
  if type(o) == "function" then cb, o = o, nil end
  o = opts(o)
  local wrapped = "function run(argv){var __r=(function(){" .. script .. "})();return JSON.stringify(__r===undefined?null:__r);}"
  local function decode(out, err)
    if not out then
      if o.check then error(err, 0) end
      return nil, err
    end
    if out == "" then return nil end
    local v, derr = zwei.json.decode(out)
    if derr then
      if o.check then error("unreadable script result: " .. derr, 0) end
      return nil, derr
    end
    return v
  end
  local run = { lang = "js", args = o.args, timeout = o.timeout }
  if cb then return M.osa(wrapped, run, function(out, err) cb(decode(out, err)) end) end
  return decode(M.osa(wrapped, run))
end

---`tell application <app> … end tell`; `app` is a name or bundle id.
function M.tell(app, body, o, cb)
  if type(o) == "function" then cb, o = o, nil end
  local target = app:find("^[%w-]+%.[%w.-]+$") and ("id " .. zwei.str.applescript(app)) or zwei.str.applescript(app)
  return M.osa("tell application " .. target .. "\n" .. body .. "\nend tell", o, cb)
end

---Split `out` into records on \30 and fields on \31, named by `keys`.
function M.rows(out, keys)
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

---AppleScript handler `mkdate(s)`; pass it `zwei.time.stamp(t, "applescript")`.
M.DATE = [[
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

function M.shortcut(name, input, cb)
  if type(input) == "function" then cb, input = input, nil end
  local argv = { "shortcuts", "run", name }
  local stdin
  if input then
    argv[#argv + 1], argv[#argv + 2] = "-i", "-"
    stdin = tostring(input)
  end
  argv[#argv + 1], argv[#argv + 2] = "-o", "-"
  return zwei.proc.sh(argv, { stdin = stdin, timeout = 120 }, cb)
end

---The front (or named) browser's current tab: `{url, title, app}`. `app` is a name or bundle id.
function M.tab(app)
  local B <const> = require "zwei.kit.browser"
  local scripted = B.scripting()
  local id
  if app then
    local a = scripted[app] and { id = app } or zwei.app.find(app)
    id = a and scripted[a.id] and a.id
  else
    local front = zwei.app.front()
    id = front and scripted[front.id] and front.id or zwei.tbl.find(B.recent(), function(x) return scripted[x] ~= nil end)
  end
  if not id then return nil, "no supported browser is running" end
  local ok, t = pcall(B.front, id)
  if not ok then return nil, t end
  if not t then return nil, "no browser window is open" end
  local a = zwei.app.find(id)
  return { url = t.url, title = t.title, app = a and a.name or id }
end

function M.shortcuts()
  local out = {}
  for name in N.proc_run_sync({ "shortcuts", "list" }, { timeout = 5 }).stdout:gmatch("[^\n]+") do out[#out + 1] = name end
  return out
end

return M
