local M = {}
local routes <const> = {}

function M.encode(s)
  return (tostring(s):gsub("[^%w%-_.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

function M.decode(s)
  return (s:gsub("+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function M.build(base, query)
  local parts = {}
  for k, v in pairs(query or {}) do parts[#parts + 1] = M.encode(k) .. "=" .. M.encode(v) end
  table.sort(parts)
  return #parts == 0 and base or base .. (base:find("?", 1, true) and "&" or "?") .. table.concat(parts, "&")
end

function M.parse(s)
  local scheme, rest = s:match("^([%a][%w+.-]*):/?/?(.*)$")
  if not scheme then return nil end
  local body, q = rest:match("^([^?]*)%??(.*)$")
  local host, path = body:match("^([^/]*)(.*)$")
  local query = {}
  for k, v in q:gmatch("([^&=]+)=?([^&]*)") do query[M.decode(k)] = M.decode(v) end
  return { scheme = scheme, host = host, path = path, query = query }
end

function M.is(s) return s:match("^%a[%w+.-]*://%S+$") ~= nil or s:match("^[%w-]+%.[%a][%w.-]*[%w/]*$") ~= nil end

function M.handle(route, fn)
  routes[route] = fn
  return function()
    if routes[route] == fn then routes[route] = nil end
  end
end

zwei._rpc.url = function(a)
  local u = M.parse(a.url)
  if not u then return false end
  local route = u.host .. u.path
  if u.host == "run" then
    return require("zwei.pkg").run(u.path:sub(2), u.query)
  end
  local fn = routes[route] or routes[u.host]
  if fn then zwei.go(fn, u.query, u) end
  return fn ~= nil
end

return M
