local N <const> = _zwei_native

local clicks <const>, order <const> = {}, {}
local M = {}

-- Click handlers for the last 50 notifications; older ones are gone from Notification Center anyway.
local function remember(id, fn)
  if not fn then return end
  if not clicks[id] then order[#order + 1] = id end
  clicks[id] = fn
  if #order > 50 then clicks[table.remove(order, 1)] = nil end
end

local function send(_, a)
  if type(a) == "string" then a = { body = a } end
  local id = a.id or ("zwei." .. N.now())
  remember(id, a.click)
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
  if fn then zwei._task.act(fn, a.action ~= "" and a.action or nil) end
end

return setmetatable(M, { __call = send })
