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
  return M.osa(string.format('tell application %q\n%s\nend tell', app, body), cb)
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

M.browsers = {
  { id = "com.apple.Safari", name = "Safari", webkit = true },
  { id = "com.apple.SafariTechnologyPreview", name = "Safari Technology Preview", webkit = true },
  { id = "com.google.Chrome", name = "Google Chrome" },
  { id = "company.thebrowser.Browser", name = "Arc" },
  { id = "com.brave.Browser", name = "Brave Browser" },
  { id = "com.microsoft.edgemac", name = "Microsoft Edge" },
  { id = "com.vivaldi.Vivaldi", name = "Vivaldi" },
  { id = "org.chromium.Chromium", name = "Chromium" },
  { id = "com.kagi.kagimacOS", name = "Orion", webkit = true },
}

---The front browser's current tab: `{url, title, app}`. Uses `app` (name or bundle id) when given.
function M.tab(app)
  local b
  local front = zwei.app.front and zwei.app.front()
  for _, x in ipairs(M.browsers) do
    if app and (x.id == app or x.name:lower() == app:lower()) then b = x break end
    if not app and front and front.id == x.id then b = x break end
  end
  if not b and not app then
    for _, x in ipairs(M.browsers) do
      if N.host("app.running.one", { id = x.id }) ~= nil then b = x break end
    end
  end
  if not b then return nil, "no supported browser is running" end
  local body = b.webkit and "set t to current tab of front window\nreturn (URL of t) & linefeed & (name of t)"
    or "set t to active tab of front window\nreturn (URL of t) & linefeed & (title of t)"
  local out, err = M.osa(string.format('tell application id %q\n%s\nend tell', b.id, body), { timeout = 5 })
  if not out then return nil, err end
  local url, title = out:match("^([^\n]*)\n?(.*)$")
  return { url = url, title = title, app = b.name }
end

function M.shortcuts()
  local r = N.proc_run_sync({ "shortcuts", "list" }, { timeout = 5 })
  return zwei.str.split(r.stdout:gsub("\n$", ""), "\n", true)
end

return M
