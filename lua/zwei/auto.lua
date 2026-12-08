local N <const> = _zwei_native

local M = {}

function M.osa(script, o, cb)
  if type(o) == "function" then cb, o = o, nil end
  o = o or {}
  local argv = { "osascript" }
  if o.lang == "js" then argv[2], argv[3] = "-l", "JavaScript" end
  argv[#argv + 1] = "-"
  for _, a in ipairs(o.args or {}) do argv[#argv + 1] = tostring(a) end
  return zwei.proc.sh(argv, { stdin = script, timeout = o.timeout or 30 }, cb)
end

function M.jxa(script, args, cb)
  if type(args) == "function" then cb, args = args, nil end
  local wrapped = "function run(argv){var __r=(function(){" .. script .. "})();return JSON.stringify(__r===undefined?null:__r);}"
  local function finish(out, err)
    if not out then return nil, err end
    return zwei.json.decode(out)
  end
  if cb then return M.osa(wrapped, { lang = "js", args = args }, function(o, e) cb(finish(o, e)) end) end
  return finish(M.osa(wrapped, { lang = "js", args = args }))
end

function M.tell(app, body, cb)
  return M.osa("tell application " .. zwei.str.applescript(app) .. "\n" .. body .. "\nend tell", cb)
end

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
  local r = N.proc_run_sync({ "shortcuts", "list" }, { timeout = 5 })
  return zwei.str.split(r.stdout:gsub("\n$", ""), "\n", true)
end

return M
