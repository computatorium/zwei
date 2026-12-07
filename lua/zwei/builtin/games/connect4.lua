local game, gfx = zwei.game, zwei.gfx
local COLS <const>, ROWS <const> = 7, 6

local C = game.new {
  id = "connect4", title = "Connect Four", icon = "symbol:circle.grid.3x3.fill", fall = true,
  board = { cols = COLS, rows = ROWS, cell = 58, gap = 6 },
  levels = { easy = { depth = 2, noise = 0.35 }, medium = { depth = 5, noise = 0.05 }, hard = { depth = 9, budget = 2.5 } },
  looks = {
    glass = { a = "accent", b = "pink", tile = "fill" },
    classic = { a = "#e5383b", b = "#ffc300", board = "#1d4ed8", tile = "#0b2a80" },
    mono = { a = "text", b = "dim", tile = "surface", board = "none" },
  },
}

local function at(cells, col, row) return cells[(row - 1) * COLS + col] end

function C.start()
  local cells = {}
  for i = 1, COLS * ROWS do cells[i] = 0 end
  return { cells = cells, turn = 1 }
end
function C.side(m) return m == 1 and "First" or "Second" end
function C.pick(_, i) return (i - 1) % COLS + 1 end
function C.digit(n) return n <= COLS and n or nil end
function C.cell(col) return col end

local ORDER <const> = { 4, 3, 5, 2, 6, 1, 7 }

function C.moves(s)
  local m = {}
  for _, col in ipairs(ORDER) do if at(s.cells, col, 1) == 0 then m[#m + 1] = col end end
  return m
end

function C.play(s, col)
  local cells = { table.unpack(s.cells, 1, COLS * ROWS) }
  for row = ROWS, 1, -1 do
    local i = (row - 1) * COLS + col
    if cells[i] == 0 then
      cells[i] = s.turn
      break
    end
  end
  return { cells = cells, turn = -s.turn }
end

local DIRS <const> = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }

local function run(cells, col, row, d, mark)
  local line = {}
  for k = 0, 3 do
    local c, r = col + d[1] * k, row + d[2] * k
    if c < 1 or c > COLS or r < 1 or r > ROWS or at(cells, c, r) ~= mark then return nil end
    line[#line + 1] = (r - 1) * COLS + c
  end
  return line
end

function C.winner(s)
  local full = true
  for row = 1, ROWS do
    for col = 1, COLS do
      local mark = at(s.cells, col, row)
      if mark == 0 then
        full = false
      else
        for _, d in ipairs(DIRS) do
          local line = run(s.cells, col, row, d, mark)
          if line then return mark, line end
        end
      end
    end
  end
  if full then return 0 end
end

function C.score(s)
  local total = 0
  for row = 1, ROWS do
    for col = 1, COLS do
      for _, d in ipairs(DIRS) do
        local mine, theirs, ok = 0, 0, true
        for k = 0, 3 do
          local c, r = col + d[1] * k, row + d[2] * k
          if c < 1 or c > COLS or r < 1 or r > ROWS then ok = false break end
          local v = at(s.cells, c, r)
          if v == s.turn then mine = mine + 1 elseif v ~= 0 then theirs = theirs + 1 end
        end
        if ok and (mine == 0 or theirs == 0) then
          total = total + ({ 0, 1, 8, 60 })[mine + 1] - ({ 0, 1, 10, 80 })[theirs + 1]
        end
      end
    end
    total = total + (at(s.cells, 4, row) == s.turn and 3 or 0)
  end
  return total
end

function C.tile(_, x, y, w, h)
  gfx.color("tile")
  gfx.circle("fill", x + w / 2, y + h / 2, w * 0.43)
end

function C.piece(mark, x, y, size)
  local r = size * 0.4
  local c = mark == 1 and "a" or "b"
  gfx.color(c)
  gfx.circle("fill", x, y, r)
  gfx.color(gfx.radial({ 1, 1, 1, 0.32 }, { 0, 0, 0, 0.22 }, 0.34, 0.28))
  gfx.circle("fill", x, y, r)
  gfx.color("#000000", 0.16)
  gfx.width(1.5)
  gfx.circle("line", x, y, r)
end

return C
