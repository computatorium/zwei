local N <const> = _zwei_native

local M = { home = N.expand("~") }

function M.join(...)
  local out = table.concat({ ... }, "/"):gsub("/+", "/")
  return out
end

function M.dir(p)
  local d = p:gsub("/+$", ""):match("^(.*)/[^/]*$")
  if not d then return p:sub(1, 1) == "/" and "/" or "." end
  return d == "" and "/" or d
end
function M.base(p) return p:match("([^/]+)/?$") or p end
function M.ext(p) return M.base(p):match("%.([^.]+)$") end
function M.stem(p) return (M.base(p):gsub("%.[^.]+$", "")) end
M.expand = N.expand

function M.short(p)
  if p == M.home then return "~" end
  if p:sub(1, #M.home + 1) == M.home .. "/" then return "~" .. p:sub(#M.home + 1) end
  return p
end

return M
