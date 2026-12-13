local N <const> = _zwei_native
local task <const> = zwei._task
local ui <const> = require "zwei.ui"
local anim <const> = require "zwei.anim"

local M = {}
local apps = {}
local seq = 0
local targets = {}

local function call(self, name, ...)
  local f = self[name]
  if type(f) == "function" then return f(self, ...) end
end

local function redraw(self) N.host("ui.redraw", { app = self._id, tree = self.ui ~= nil }) end

local function run(self, fn, ...)
  local t = task.act(fn, ...)
  if not t:done() then
    t.waiters[#t.waiters + 1] = function()
      if apps[self._id] == self then redraw(self) end
    end
  end
  return t
end

function M.push(V, args)
  seq = seq + 1
  local id = seq
  local self = setmetatable({ _id = id, redraw = redraw }, { __index = V })
  apps[id] = self
  local load
  local view = N.view_push {
    title = V.title, placeholder = V.placeholder, icon = V.icon,
    data = { kind = "app", app = id, icon = V.icon, input = V.search or false },
    close = function()
      apps[id] = nil
      if load then load:cancel() end
      call(self, "close")
    end,
  }
  local t = run(self, call, self, "load", args)
  if not t:done() then
    if apps[id] == self then
      load = t
      t.on_done = function() load = nil end
    else
      t:cancel()
    end
  end
  return self, view
end

function M.app(id) return apps[id] end

function M.mount(V, args)
  seq = seq + 1
  local self = setmetatable({ _id = seq, redraw = redraw }, { __index = V })
  apps[seq] = self
  run(self, call, self, "load", args)
  return self
end

function M.unmount(self)
  if apps[self._id] ~= self then return end
  call(self, "close")
  apps[self._id] = nil
end

local function size(self)
  local s = self.size
  if type(s) == "function" then s = s(self) end
  if type(s) == "table" then return s[1] or s.w, s[2] or s.h end
end

zwei._rpc["ui.render"] = function(a)
  local self = apps[a.app]
  if not self then return {} end
  local w, h = size(self)
  local tree, nodes
  if self.ui then
    local ok, root = xpcall(self.ui, debug.traceback, self)
    if not ok then
      N.report(self.title or "view", root)
      root = ui.col { pad = 20, ui.text { "This view failed to draw", style = "headline" },
                      ui.text { tostring(root):match("^[^\n]*"), color = "dim", lines = 4 } }
    end
    tree, nodes = ui.build(root)
  else
    tree = { t = "canvas", id = 1, focus = true, animate = self.live or false, menu = self.menu ~= nil }
    nodes = { [1] = {
      draw = function(cw, ch) return call(self, "draw", cw, ch) end,
      update = function(dt) return call(self, "update", dt) end,
      menu = self.menu and function() return self:menu() end,
      app = true,
    } }
  end
  self._nodes = nodes
  return { tree = tree, w = w, h = h, escape = self.escape or false }
end

local mouse <const> = { mousepressed = true, mousereleased = true, mousemoved = true, wheelmoved = true,
                        dropped = true, zoomed = true, mouseleft = true }

zwei._rpc["ui.event"] = function(a)
  local self = apps[a.app]
  if not self then return { render = false } end
  local n = self._nodes and self._nodes[a.node]
  local t = a.type
  if t == "query" then
    run(self, call, self, "query", a.text)
    return { render = true }
  end
  if t == "keypressed" then
    local handled = false
    local h = n and n.keypressed
    if h then
      handled = h(a.key, a) ~= false
    elseif self.keypressed then
      handled = self:keypressed(a.key, a) ~= false
    end
    return { handled = handled, render = handled and self.ui ~= nil }
  end
  if mouse[t] then
    if a.x then zwei.gfx.pointer(a.x, a.y) end
    local h = n and n[t]
    local fn
    if t == "wheelmoved" then
      fn = function(...) if h then return h(...) end return call(self, t, ...) end
      run(self, fn, a.dx, a.dy, a)
    elseif t == "dropped" then
      fn = function(...) if h then return h(...) end return call(self, "drop", ...) end
      run(self, fn, a, a.x, a.y)
    elseif h or (n and n.app and self[t]) then
      if h then run(self, h, a.x, a.y, a.button, a) else run(self, call, self, t, a.x, a.y, a.button, a) end
    end
    return { render = t ~= "mousemoved" and self.ui ~= nil }
  end
  if not n then return { render = false } end
  if t == "click" and n.on then
    run(self, n.on, self)
  elseif t == "change" then
    if n.bind then ui.write(n.bind, a.value) end
    if n.change then run(self, n.change, a.value) end
  elseif t == "submit" then
    if n.submit then run(self, n.submit, a.value) end
  elseif t == "menu" then
    local items = type(n.menu) == "function" and n.menu() or n.menu
    self._menu = items
    return { menu = require("zwei.menu").describe(items), render = false }
  elseif t == "menupick" then
    local item = require("zwei.menu").at(self._menu, a.path)
    if item and item.run then run(self, item.run) end
  end
  return { render = true }
end

function M.target(prefix, fn) targets[prefix] = fn end

function zwei._draw(target, w, h, dt)
  anim.tick()
  local kind, rest = target:match("^(%a+):(.*)$")
  if kind == "node" then
    local app, node = rest:match("^(%d+):(%d+)$")
    local self = apps[tonumber(app)]
    local n = self and self._nodes and self._nodes[tonumber(node)]
    if not n then return false end
    if n.update then n.update(dt) end
    if n.draw then n.draw(w, h) end
    return (self.live or n.animate or anim.busy()) and true or false
  end
  local fn = targets[kind]
  if fn then return fn(rest, w, h, dt) and true or anim.busy() end
  return false
end

return M
