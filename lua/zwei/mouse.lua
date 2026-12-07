local N <const> = _zwei_native
local M = {}
function M.pos()
  local p = N.host("mouse.pos", {}) or {}
  return p.x, p.y
end
function M.move(x, y) return N.host("mouse.move", { x = x, y = y }) end
function M.click(x, y, button, clicks) return N.host("mouse.click", { x = x, y = y, button = button or 1, clicks = clicks or 1 }) end
function M.scroll(dx, dy) return N.host("mouse.scroll", { dx = dx or 0, dy = dy or 0 }) end
return M
