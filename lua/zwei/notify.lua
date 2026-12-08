local N <const> = _zwei_native

local clicks <const> = {}
local M = {}

local function send(_, a)
  if type(a) == "string" then a = { body = a } end
  local id = a.id or ("zwei." .. N.now())
  clicks[id] = a.click
  local o = zwei.opt.notify
  if not o.enabled then return id end
  if a.sound == nil and o.sound ~= "" then a.sound = o.sound end
  if zwei.headless then
    N.proc_spawn({ "osascript", "-e", "display notification " .. zwei.str.applescript(a.body or "")
                   .. " with title " .. zwei.str.applescript(a.title or "Zwei") }, {}, function() end)
    return id
  end
  N.host("notify", { id = id, title = a.title or "Zwei", body = a.body, sound = a.sound, subtitle = a.subtitle,
                     actions = a.actions })
  return id
end

function M.clear(id) N.host("notify.clear", { id = id }) end

zwei._rpc["notify.click"] = function(a)
  local fn = clicks[a.id]
  if fn then zwei.go(fn, a.action ~= "" and a.action or nil) end
end

return setmetatable(M, { __call = send })
