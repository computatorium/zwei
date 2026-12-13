local N <const> = _zwei_native

local M = {}
local active = {}
local springs = {}
local last = N.now and N.now() or 0

local E <const> = {}
E.linear = function(t) return t end
E["in"] = function(t) return t * t * t end
E.out = function(t) t = 1 - t; return 1 - t * t * t end
E.inout = function(t) return t < 0.5 and 4 * t * t * t or 1 - (-2 * t + 2) ^ 3 / 2 end
E.back = function(t) local c = 1.70158; t = t - 1; return 1 + (c + 1) * t * t * t + c * t * t end
E.bounce = function(t)
  local n, d = 7.5625, 2.75
  if t < 1 / d then return n * t * t end
  if t < 2 / d then t = t - 1.5 / d; return n * t * t + 0.75 end
  if t < 2.5 / d then t = t - 2.25 / d; return n * t * t + 0.9375 end
  t = t - 2.625 / d
  return n * t * t + 0.984375
end
E.elastic = function(t)
  if t == 0 or t == 1 then return t end
  return 2 ^ (-10 * t) * math.sin((t * 10 - 0.75) * (2 * math.pi / 3)) + 1
end

M.eases = E

function M.ease(name, t) return (E[name] or E.out)(math.max(0, math.min(1, t))) end

local function motion()
  local ok, v = pcall(N.opt_get, "appearance.motion")
  return ok and v or 1
end

local Tween = {}
Tween.__index = Tween

function M.tween(obj, to, secs, ease)
  local scale = motion()
  local tw = setmetatable({ obj = obj, to = to, from = {}, t0 = N.now(), secs = (secs or 0.25) * scale,
                            ease = type(ease) == "function" and ease or E[ease or "out"] or E.out }, Tween)
  for k, v in pairs(to) do
    if type(v) ~= "number" then error("anim.tween: " .. tostring(k) .. " must animate to a number", 2) end
    tw.from[k] = tonumber(obj[k]) or v
  end
  for i = #active, 1, -1 do
    local other = active[i]
    if other.obj == obj then
      for k in pairs(to) do other.to[k], other.from[k] = nil, nil end
      if next(other.to) == nil then
        table.remove(active, i)
        if other.on_done then zwei.go(other.on_done) end
      end
    end
  end
  if tw.secs <= 0 then
    for k, v in pairs(to) do obj[k] = v end
    tw.finished = true
    return tw
  end
  active[#active + 1] = tw
  N.host("ui.redraw", {})
  return tw
end

function Tween:stop()
  for i, tw in ipairs(active) do
    if tw == self then
      self.finished = true
      return table.remove(active, i)
    end
  end
end

function Tween:done(fn)
  if self.finished then
    zwei.go(fn)
  else
    self.on_done = fn
  end
  return self
end

function M.spring(obj, to, o)
  o = o or {}
  for k, v in pairs(to) do
    local key = tostring(obj) .. k
    local s = springs[key]
    if not s then
      s = { obj = obj, k = k, v = 0 }
      springs[key] = s
    end
    s.target, s.stiffness, s.damping = v, o.stiffness or 260, o.damping or 26
    if motion() <= 0 then obj[k], s.v = v, 0 end
  end
  N.host("ui.redraw", {})
end

function M.after(secs, fn) return zwei.timer.after(secs * motion(), fn) end

function M.tick()
  local now = N.now()
  local dt = math.min(0.05, now - last)
  last = now
  local i = 1
  while i <= #active do
    local tw = active[i]
    local p = math.min(1, (now - tw.t0) / tw.secs)
    local ok, e = pcall(tw.ease, p)
    if not ok then e = p end
    for k, to in pairs(tw.to) do
      local from = tw.from[k]
      tw.obj[k] = from + (to - from) * e
    end
    if p >= 1 then
      table.remove(active, i)
      tw.finished = true
      if tw.on_done then zwei.go(tw.on_done) end
    else
      i = i + 1
    end
  end
  for key, s in pairs(springs) do
    local x = s.obj[s.k] or s.target
    local steps = 4
    local h = dt / steps
    for _ = 1, steps do
      local a = -s.stiffness * (x - s.target) - s.damping * s.v
      s.v = s.v + a * h
      x = x + s.v * h
    end
    if math.abs(x - s.target) < 0.01 and math.abs(s.v) < 0.01 then
      x = s.target
      springs[key] = nil
    end
    s.obj[s.k] = x
  end
end

function M.busy() return #active > 0 or next(springs) ~= nil end

return M
