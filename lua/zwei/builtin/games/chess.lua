local game, gfx = zwei.game, zwei.gfx

local P <const>, N <const>, B <const>, R <const>, Q <const>, K <const> = 1, 2, 3, 4, 5, 6
local VALUE <const> = { 100, 320, 330, 500, 900, 0 }
local KNIGHT <const> = { { -2, -1 }, { -2, 1 }, { -1, -2 }, { -1, 2 }, { 1, -2 }, { 1, 2 }, { 2, -1 }, { 2, 1 } }
local DIAG <const> = { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }
local LINE <const> = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }
local ALL <const> = { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 }, { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }

local Ch = game.new {
  id = "chess", title = "Chess", icon = "symbol:crown",
  board = { cols = 8, rows = 8, cell = 54, gap = 0, pad = 14 },
  levels = { easy = { depth = 1, noise = 0.3 }, medium = { depth = 3, budget = 1.2 }, hard = { depth = 6, budget = 3 } },
  looks = {
    glass = { light = { "text", 0.05 }, dark = { "accent", 0.3 }, white = "#fbfbf8", black = "#28282c" },
    wood = { light = "#eed7b2", dark = "#b7865a", board = "#6e4b2f", white = "#fffaf0", black = "#2a1d14" },
    slate = { light = "#e2e8ec", dark = "#8ba2af", board = "none", white = "#ffffff", black = "#1f2a33" },
    night = { light = "#3b404c", dark = "#272b34", board = "#1b1e24", white = "#e9e9ee", black = "#0d0e11" },
  },
}

local function rc(i) return (i - 1) // 8, (i - 1) % 8 end
local function at(r, c) return (r >= 0 and r < 8 and c >= 0 and c < 8) and r * 8 + c + 1 or nil end
local function sign(p) return p > 0 and 1 or p < 0 and -1 or 0 end

function Ch.start()
  local back = { R, N, B, Q, K, B, N, R }
  local b = {}
  for i = 1, 64 do b[i] = 0 end
  for c = 1, 8 do
    b[c], b[8 + c], b[48 + c], b[56 + c] = -back[c], -P, P, back[c]
  end
  return { b = b, turn = 1, castle = "KQkq", ep = 0, half = 0 }
end

function Ch.at(s, i) return s.b[i] end
function Ch.side(m) return m == 1 and "White" or "Black" end

local function attacked(b, i, by)
  local r, c = rc(i)
  for _, dc in ipairs { -1, 1 } do
    local j = at(r + by, c + dc)
    if j and b[j] == P * by then return true end
  end
  for _, d in ipairs(KNIGHT) do
    local j = at(r + d[1], c + d[2])
    if j and b[j] == N * by then return true end
  end
  for _, d in ipairs(ALL) do
    local j = at(r + d[1], c + d[2])
    if j and b[j] == K * by then return true end
  end
  for set, kinds in pairs { [DIAG] = { B, Q }, [LINE] = { R, Q } } do
    for _, d in ipairs(set) do
      local rr, cc = r + d[1], c + d[2]
      while true do
        local j = at(rr, cc)
        if not j then break end
        local p = b[j]
        if p ~= 0 then
          if p == kinds[1] * by or p == kinds[2] * by then return true end
          break
        end
        rr, cc = rr + d[1], cc + d[2]
      end
    end
  end
  return false
end

local function king(b, side)
  for i = 1, 64 do if b[i] == K * side then return i end end
end

local function pseudo(s)
  local b, me, out = s.b, s.turn, {}
  local function add(from, to) out[#out + 1] = from * 100 + to end
  for i = 1, 64 do
    local p = b[i]
    if sign(p) == me then
      local kind, r, c = math.abs(p), rc(i)
      if kind == P then
        local f = at(r - me, c)
        if f and b[f] == 0 then
          add(i, f)
          local start = me == 1 and 6 or 1
          local f2 = at(r - 2 * me, c)
          if r == start and b[f2] == 0 then add(i, f2) end
        end
        for _, dc in ipairs { -1, 1 } do
          local t = at(r - me, c + dc)
          if t and (sign(b[t]) == -me or t == s.ep) then add(i, t) end
        end
      elseif kind == N or kind == K then
        for _, d in ipairs(kind == N and KNIGHT or ALL) do
          local t = at(r + d[1], c + d[2])
          if t and sign(b[t]) ~= me then add(i, t) end
        end
      else
        local dirs = kind == B and DIAG or kind == R and LINE or ALL
        for _, d in ipairs(dirs) do
          local rr, cc = r + d[1], c + d[2]
          while true do
            local t = at(rr, cc)
            if not t or sign(b[t]) == me then break end
            add(i, t)
            if b[t] ~= 0 then break end
            rr, cc = rr + d[1], cc + d[2]
          end
        end
      end
    end
  end
  local home = me == 1 and 61 or 5
  if b[home] == K * me and not attacked(b, home, -me) then
    local ks, qs = me == 1 and "K" or "k", me == 1 and "Q" or "q"
    if s.castle:find(ks, 1, true) and b[home + 1] == 0 and b[home + 2] == 0 and b[home + 3] == R * me
      and not attacked(b, home + 1, -me) and not attacked(b, home + 2, -me) then
      add(home, home + 2)
    end
    if s.castle:find(qs, 1, true) and b[home - 1] == 0 and b[home - 2] == 0 and b[home - 3] == 0
      and b[home - 4] == R * me and not attacked(b, home - 1, -me) and not attacked(b, home - 2, -me) then
      add(home, home - 2)
    end
  end
  return out
end

function Ch.play(s, m)
  local from, to = m // 100, m % 100
  local b = { table.unpack(s.b, 1, 64) }
  local p, me = b[from], s.turn
  local captured = b[to]
  if math.abs(p) == P and to == s.ep and captured == 0 then
    b[to + 8 * me] = 0
    captured = -P * me
  end
  b[to], b[from] = p, 0
  local tr = rc(to)
  if math.abs(p) == P and (tr == 0 or tr == 7) then b[to] = Q * me end
  if math.abs(p) == K and math.abs(to - from) == 2 then
    if to > from then b[to - 1], b[to + 1] = b[to + 1], 0 else b[to + 1], b[to - 2] = b[to - 2], 0 end
  end
  local castle = s.castle
  local function drop(ch) castle = castle:gsub(ch, "") end
  if p == K then drop("K") drop("Q") end
  if p == -K then drop("k") drop("q") end
  for sq, ch in pairs { [64] = "K", [57] = "Q", [8] = "k", [1] = "q" } do
    if from == sq or to == sq then drop(ch) end
  end
  local ep = (math.abs(p) == P and math.abs(to - from) == 16) and (from + to) // 2 or 0
  local half = (math.abs(p) == P or captured ~= 0) and 0 or s.half + 1
  return { b = b, turn = -me, castle = castle, ep = ep, half = half }
end

local cache = setmetatable({}, { __mode = "k" })

function Ch.moves(s)
  local hit = cache[s]
  if hit then return hit end
  local legal, caps = {}, {}
  for _, m in ipairs(pseudo(s)) do
    local n = Ch.play(s, m)
    local k = king(n.b, s.turn)
    if k and not attacked(n.b, k, -s.turn) then
      local victim = s.b[m % 100]
      if victim ~= 0 then caps[#caps + 1] = { m, VALUE[math.abs(victim)] } else legal[#legal + 1] = m end
    end
  end
  table.sort(caps, function(a, b) return a[2] > b[2] end)
  local out = {}
  for _, c in ipairs(caps) do out[#out + 1] = c[1] end
  for _, m in ipairs(legal) do out[#out + 1] = m end
  cache[s] = out
  return out
end

local function check(s)
  local k = king(s.b, s.turn)
  return k ~= nil and attacked(s.b, k, -s.turn)
end

function Ch.winner(s)
  if #Ch.moves(s) == 0 then return check(s) and -s.turn or 0 end
  if s.half >= 100 then return 0 end
  for i = 1, 64 do
    local p = math.abs(s.b[i])
    if p ~= 0 and p ~= K then return nil end
  end
  return 0
end

function Ch.status(s) return check(s) and "Check" or nil end

function Ch.score(s)
  local total = 0
  for i = 1, 64 do
    local p = s.b[i]
    if p ~= 0 then
      local kind, side = math.abs(p), sign(p)
      local r, c = rc(i)
      local v = VALUE[kind]
      if kind == N or kind == B then
        v = v + (7 - math.abs(r - 3.5) - math.abs(c - 3.5)) * 5
      elseif kind == P then
        v = v + (side == 1 and (6 - r) or (r - 1)) * 7 + (c >= 2 and c <= 5 and 6 or 0)
      elseif kind == K then
        v = v + (((side == 1 and r == 7) or (side == -1 and r == 0)) and 20 or 0)
      end
      total = total + v * side
    end
  end
  return total * s.turn
end

function Ch.pick(s, i, sel)
  if sel then
    for _, m in ipairs(Ch.moves(s)) do
      if m // 100 == sel and m % 100 == i then return m end
    end
  end
  if sign(s.b[i]) == s.turn then return { select = i } end
end

function Ch.targets(s, sel)
  local out = {}
  for _, m in ipairs(Ch.moves(s)) do
    if m // 100 == sel then out[#out + 1] = m % 100 end
  end
  return out
end

function Ch.hinted(m) return m end

function Ch.tile(i, x, y, w, h)
  local r, c = rc(i)
  gfx.color((r + c) % 2 == 0 and "light" or "dark")
  gfx.rect("fill", x, y, w, h)
  gfx.font(9, "semibold")
  gfx.color((r + c) % 2 == 0 and "dark" or "light")
  if c == 0 then gfx.text(tostring(8 - r), x + 3, y + 2) end
  if r == 7 then gfx.text(string.char(97 + c), x, y + h - 13, { w = w - 3, align = "right" }) end
end

local SHAPES <const> = {
  [P] = function(p)
    p:poly(34, 80, 66, 80, 58, 57, 42, 57)
    p:rect(38, 51, 24, 8, 3)
    p:circle(50, 39, 13)
  end,
  [R] = function(p)
    p:poly(33, 80, 67, 80, 62, 44, 38, 44)
    p:rect(30, 34, 40, 12, 2)
    p:rect(30, 22, 10, 14, 1.5)
    p:rect(45, 22, 10, 14, 1.5)
    p:rect(60, 22, 10, 14, 1.5)
  end,
  [N] = function(p)
    p:poly(32, 80, 68, 80, 68, 62, 66, 46, 60, 32, 53, 24, 50, 14, 45, 22, 36, 27, 28, 37, 23, 48, 28, 55, 37, 52,
           44, 50, 40, 61, 34, 70)
  end,
  [B] = function(p)
    p:poly(36, 80, 64, 80, 57, 58, 43, 58)
    p:rect(38, 53, 24, 7, 3)
    p:circle(50, 37, 15)
    p:circle(50, 17, 5)
  end,
  [Q] = function(p)
    p:poly(34, 80, 66, 80, 59, 48, 41, 48)
    p:poly(30, 50, 70, 50, 77, 24, 65, 37, 61, 17, 55, 35, 50, 13, 45, 35, 39, 17, 35, 37, 23, 24)
    for _, t in ipairs { { 23, 22 }, { 39, 15 }, { 50, 11 }, { 61, 15 }, { 77, 22 } } do p:circle(t[1], t[2], 4) end
  end,
  [K] = function(p)
    p:poly(34, 80, 66, 80, 60, 46, 40, 46)
    p:rect(33, 38, 34, 10, 4)
    p:circle(50, 34, 12)
    p:rect(47, 8, 6, 22, 1.5)
    p:rect(40, 13, 20, 6, 1.5)
  end,
}

function Ch.piece(mark, x, y, size, t)
  if mark == 0 then return end
  local white = mark > 0
  local s = size / 100 * (0.85 + 0.15 * t)
  gfx.push()
  gfx.move(x - 50 * s, y - 52 * s)
  gfx.scale(s)
  gfx.alpha(math.min(1, t * 1.5))
  local base = gfx.path():rect(22, 80, 56, 10, 4)
  SHAPES[math.abs(mark)](base)
  gfx.shadow(3 / s, 0, 1.5 / s, 0, 0, 0, 0.28)
  gfx.color(white and "white" or "black")
  gfx.draw("fill", base)
  gfx.shadow()
  gfx.width(2.2)
  gfx.join("round")
  gfx.color(white and { 0, 0, 0, 0.55 } or { 1, 1, 1, 0.22 })
  gfx.draw("line", base)
  local kind = math.abs(mark)
  gfx.color(white and { 0, 0, 0, 0.6 } or { 1, 1, 1, 0.55 })
  if kind == N then gfx.circle("fill", 43, 34, 2.6) end
  if kind == B then
    gfx.width(2.6)
    gfx.cap("round")
    gfx.line(55, 30, 47, 40)
  end
  gfx.pop()
end

return Ch
