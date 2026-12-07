local anim <const> = require "zwei.anim"
local gfx <const> = require "zwei.gfx"

local BAR <const> = 52

return function(G, game)
  local B = game.board(G.board)
  local bw, bh = B:size()
  local key = "games." .. G.id .. "."
  local V = { title = G.title, icon = G.icon, size = { bw, bh + BAR }, escape = false }

  local function opt(name) return zwei.option.get(key .. name) end
  local function look() return G.looks[opt("look")] or select(2, next(G.looks)) end
  local function sound(name) if zwei.opt.games.sound then zwei.audio.play(name) end end

  local scores = zwei.store("games")

  function V:load()
    self.alternate = false
    self:new()
  end

  function V:new()
    self.gen = (self.gen or 0) + 1
    self.s = G.start()
    self.history = {}
    self.sel, self.last, self.hint, self.drag, self.result = nil, nil, nil, nil, nil
    self.land, self.slide = {}, {}
    self.cursor = self.cursor or math.ceil(B.cols * B.rows / 2)
    local first = opt("first")
    if first == "alternate" then self.alternate = not self.alternate end
    self.human = (first == "computer" or (first == "alternate" and not self.alternate)) and -1 or 1
    self.win = { t = 0 }
    self:advance()
  end

  function V:mine() return self.two or self.s.turn == self.human end

  function V:advance()
    local w, line = G.winner(self.s)
    if w ~= nil then
      self.result, self.line = w, line
      anim.tween(self.win, { t = 1 }, 0.45, "out")
      local rec = scores[G.id] or { win = 0, loss = 0, draw = 0 }
      if not self.two then
        local k = w == 0 and "draw" or (w == self.human and "win" or "loss")
        rec[k] = rec[k] + 1
        scores[G.id] = rec
        sound(k == "win" and "Glass" or k == "loss" and "Basso" or "Tink")
      end
      return
    end
    if not self:mine() then self:think() end
  end

  function V:think()
    local gen, level = self.gen, G.levels[opt("difficulty")] or G.levels.medium
    self.thinking = true
    self:redraw()
    zwei.go(function()
      local t0 = zwei.time.now()
      local m, err = game.search { rules = G.module, state = self.s, depth = level.depth, noise = level.noise,
                                   budget = level.budget }
      local wait = 0.35 - (zwei.time.now() - t0)
      if wait > 0 then zwei.wait(wait) end
      if gen ~= self.gen then return end
      self.thinking = false
      if m == nil then
        if err then zwei.log.error(G.id, err) end
        return self:redraw()
      end
      self:apply(m)
    end)
  end

  function V:apply(m, dragged)
    local before = self.s
    self.history[#self.history + 1] = before
    self.s = G.play(before, m)
    self.sel, self.hint = nil, nil
    self.last = {}
    local vacated, filled = {}, {}
    for i = 1, B.cols * B.rows do
      local a, b = G.at(before, i), G.at(self.s, i)
      if a ~= b then
        self.last[i] = true
        if b == 0 or b == nil then vacated[#vacated + 1] = i else filled[#filled + 1] = i end
      end
    end
    for _, i in ipairs(filled) do
      local mark = G.at(self.s, i)
      local from
      for j, v in ipairs(vacated) do
        if G.at(before, v) == mark then
          from = table.remove(vacated, j)
          break
        end
      end
      if from and not dragged then
        local fx, fy = B:center(from)
        local tx, ty = B:center(i)
        local sl = { x = fx, y = fy }
        self.slide[i] = sl
        anim.tween(sl, { x = tx, y = ty }, 0.22, "inout"):done(function() self.slide[i] = nil end)
      elseif not from then
        local l = { t = 0 }
        self.land[i] = l
        if G.fall then
          anim.tween(l, { t = 1 }, 0.42, "bounce")
        else
          anim.tween(l, { t = 1 }, 0.28, "back")
        end
      end
    end
    sound("Pop")
    self:advance()
    self:redraw()
  end

  function V:try(i)
    if not i or self.result or self.thinking or not self:mine() then return false end
    local m = G.pick(self.s, i, self.sel)
    if type(m) == "table" and m.select then
      self.sel = m.select
      return true
    end
    local legal = m ~= nil and G.legal(G, self.s, m) or nil
    if legal then
      self:apply(legal)
      return true
    end
    self.sel = nil
    return false
  end

  function V:undo()
    if #self.history == 0 then return end
    self.gen = self.gen + 1
    self.thinking = false
    repeat
      self.s = table.remove(self.history)
    until #self.history == 0 or self:mine()
    self.result, self.line, self.sel, self.last, self.hint = nil, nil, nil, nil, nil
    self.win = { t = 0 }
    if not self:mine() then self:think() end
  end

  function V:hinted()
    if self.result or not self:mine() then return end
    local gen = self.gen
    zwei.go(function()
      local m = game.search { rules = G.module, state = self.s, depth = G.levels.hard.depth, budget = 1 }
      if gen ~= self.gen or m == nil then return end
      self.hint = G.hinted and G.hinted(m) or m
      self:redraw()
      zwei.wait(1.6)
      if self.hint then
        self.hint = nil
        self:redraw()
      end
    end)
  end

  local function cells_of(m)
    if type(m) == "number" and m > B.cols * B.rows and m >= 100 then return { m // 100, m % 100 } end
    if type(m) == "number" and G.cell then return { G.cell(m) } end
    return { m }
  end

  function V:status()
    local turn = self.s.turn
    local side = G.side and G.side(turn) or (turn == 1 and "First" or "Second")
    if self.result then
      if self.result == 0 then return "Draw", "equal.circle" end
      if self.two then return side and ((G.side and G.side(self.result) or "") .. " wins") or "Game over", "crown" end
      return self.result == self.human and "You win" or "You lose", self.result == self.human and "crown.fill" or "flag"
    end
    if self.thinking then return "Thinking", "ellipsis" end
    local note = G.status and G.status(self.s)
    if self.two then return side .. " to move" .. (note and " · " .. note or ""), "circle.lefthalf.filled" end
    return "Your move" .. (note and " · " .. note or ""), "hand.point.up"
  end

  local fit = { s = 1, x = 0, y = 0 }

  function V:draw(cw, ch)
    local s = math.max(0.5, math.min(1.5, cw / bw, (ch or bh + BAR) / (bh + BAR)))
    fit.s, fit.x, fit.y = s, (cw - bw * s) / 2, ((ch or bh + BAR) - (bh + BAR) * s) / 2
    gfx.push()
    gfx.move(fit.x, fit.y)
    gfx.scale(s)
    self:paint(bw)
    gfx.pop()
  end

  function V:paint(w)
    local L = look()
    gfx.palette(L)
    local text, symbol = self:status()
    gfx.color("dim")
    gfx.symbol(symbol, 14 + 9, BAR / 2, 18)
    gfx.color("text")
    gfx.font(14, "semibold")
    gfx.text(text, 38, BAR / 2, { valign = "middle" })
    local rec = scores[G.id]
    if rec and not self.two then
      gfx.font(12, "medium", "rounded")
      gfx.color("dim")
      gfx.text(string.format("%d · %d · %d", rec.win, rec.draw, rec.loss), 0, BAR / 2,
               { w = w - 16, align = "right", valign = "middle" })
    end

    gfx.push()
    gfx.move(0, BAR - 6)
    if (L.board or "glass") == "glass" then
      gfx.glass(4, 0, bw - 8, bh, 20)
    elseif L.board ~= "none" then
      gfx.color(L.board)
      gfx.rect("fill", 4, 0, bw - 8, bh, 20)
    end

    local hover = B:at(gfx.mouse())
    local targets = {}
    if self.sel and G.targets then
      for _, t in ipairs(G.targets(self.s, self.sel)) do targets[t] = true end
    end
    local hinted = {}
    if self.hint then for _, c in ipairs(cells_of(self.hint)) do hinted[c] = true end end

    for i = 1, B.cols * B.rows do
      local x, y, cw, ch = B:rect(i)
      if G.tile then
        G.tile(i, x, y, cw, ch, L)
      else
        gfx.color(L.tile or "fill")
        gfx.rect("fill", x, y, cw, ch, cw * 0.2)
      end
      local r = G.tile and 0 or cw * 0.2
      if self.last and self.last[i] then
        gfx.color("accent", 0.16)
        gfx.rect("fill", x, y, cw, ch, r)
      end
      if self.sel == i then
        gfx.color("accent", 0.32)
        gfx.rect("fill", x, y, cw, ch, r)
      end
      if hinted[i] then
        gfx.color("green", 0.3)
        gfx.rect("fill", x, y, cw, ch, r)
      end
      if hover == i and self:mine() and not self.result and not self.thinking then
        gfx.color("text", 0.07)
        gfx.rect("fill", x, y, cw, ch, r)
      end
      if self.keys and self.cursor == i then
        gfx.color("accent")
        gfx.width(2)
        gfx.rect("line", x + 1, y + 1, cw - 2, ch - 2, r)
      end
    end

    for i = 1, B.cols * B.rows do
      local mark = G.at(self.s, i)
      if mark and mark ~= 0 and not (self.drag and self.drag.moved and self.drag.i == i) then
        local cx, cy = B:center(i)
        local t = self.land[i] and self.land[i].t or 1
        local sl = self.slide[i]
        if sl then cx, cy = sl.x, sl.y end
        if G.fall and t < 1 then
          local top = -B.cell * 0.6
          cy = top + (cy - top) * t
          t = 1
        end
        G.piece(mark, cx, cy, B.cell, t, L)
      end
    end

    for i in pairs(targets) do
      local cx, cy = B:center(i)
      gfx.color("text", 0.22)
      if G.at(self.s, i) ~= 0 then
        gfx.width(3)
        gfx.circle("line", cx, cy, B.cell * 0.44)
      else
        gfx.circle("fill", cx, cy, B.cell * 0.13)
      end
    end

    if self.drag and self.drag.moved then
      local mx, my = gfx.mouse()
      gfx.shadow(14, 0, 6)
      G.piece(G.at(self.s, self.drag.i), mx, my, B.cell * 1.08, 1, L)
      gfx.shadow()
    end

    if self.line and self.win.t > 0 then
      local ax, ay = B:center(self.line[1])
      local zx, zy = B:center(self.line[#self.line])
      local t = self.win.t
      gfx.color("accent", 0.9)
      gfx.width(B.cell * 0.09)
      gfx.cap("round")
      gfx.line(ax, ay, ax + (zx - ax) * t, ay + (zy - ay) * t)
    end
    gfx.pop()
  end

  local function cell(x, y) return B:at((x - fit.x) / fit.s, (y - fit.y) / fit.s - (BAR - 6)) end

  function V:mousepressed(x, y, button)
    if button ~= 1 then return end
    self.keys = false
    local i = cell(x, y)
    if not i then
      self.sel = nil
      return
    end
    local before = self.sel
    if self:try(i) and self.sel and self.sel ~= before then
      self.drag = { i = i, moved = false }
    elseif self.sel == i then
      self.drag = { i = i, moved = false }
    end
  end

  function V:mousemoved(_, _, _, e)
    if self.drag and e.down then self.drag.moved = true end
  end

  function V:mousereleased(x, y)
    local d = self.drag
    self.drag = nil
    if not d or not d.moved then return end
    local i = cell(x, y)
    if i and i ~= d.i then
      local m = G.pick(self.s, i, d.i)
      local legal = m ~= nil and type(m) ~= "table" and G.legal(G, self.s, m) or nil
      if legal then return self:apply(legal, true) end
    end
  end

  local moves <const> = { left = { -1, 0 }, right = { 1, 0 }, up = { 0, -1 }, down = { 0, 1 },
                          h = { -1, 0 }, l = { 1, 0 }, k = { 0, -1 }, j = { 0, 1 } }

  function V:keypressed(k)
    local d = moves[k]
    if d then
      self.keys = true
      local col, row = B:pos(self.cursor)
      col = math.max(1, math.min(B.cols, col + d[1]))
      row = math.max(1, math.min(B.rows, row + d[2]))
      self.cursor = B:index(col, row)
      return true
    end
    if k == "enter" or k == "space" then
      self.keys = true
      return self:try(self.cursor) or true
    end
    local n = tonumber(k)
    if n and n >= 1 then
      local i = G.digit and G.digit(n, B) or n
      if i and i <= B.cols * B.rows then
        self.cursor = i
        self:try(i)
      end
      return true
    end
    if k == "cmd+n" or k == "n" then self:new() return true end
    if k == "cmd+z" or k == "u" then self:undo() return true end
    if k == "?" or k == "shift+/" then self:hinted() return true end
    if k == "escape" and self.sel then
      self.sel = nil
      return true
    end
    return false
  end

  local function choose(name, values)
    local cur = opt(name)
    local items = {}
    for _, v in ipairs(values) do
      items[#items + 1] = { zwei.str.title(v), checked = v == cur, run = function() zwei.option.set(key .. name, v) end }
    end
    return items
  end

  function V:menu()
    local levels, looks = {}, {}
    for k in pairs(G.levels) do levels[#levels + 1] = k end
    local order = { easy = 1, medium = 2, hard = 3 }
    table.sort(levels, function(a, b) return (order[a] or 9) < (order[b] or 9) end)
    for k in pairs(G.looks) do looks[#looks + 1] = k end
    table.sort(looks)
    return {
      { "New Game", icon = "symbol:arrow.counterclockwise", key = "cmd+n", run = function() self:new() end },
      { "Undo Move", icon = "symbol:arrow.uturn.backward", key = "cmd+z", disabled = #self.history == 0,
        run = function() self:undo() end },
      { "Show Hint", icon = "symbol:lightbulb", key = "?", disabled = not self:mine() or self.result ~= nil,
        run = function() self:hinted() end },
      "-",
      { "Difficulty", icon = "symbol:dial.medium", items = choose("difficulty", levels) },
      { "First Move", icon = "symbol:flag", items = choose("first", { "you", "computer", "alternate" }) },
      { "Look", icon = "symbol:paintpalette", items = choose("look", looks) },
      { "Two Players", icon = "symbol:person.2", checked = self.two or false, run = function()
        self.two = not self.two
        self:new()
      end },
      "-",
      { "Sounds", icon = "symbol:speaker.wave.2", checked = zwei.opt.games.sound,
        run = function() zwei.option.set("games.sound", not zwei.opt.games.sound) end },
      { "Reset Score", icon = "symbol:trash", run = function() scores[G.id] = nil end },
    }
  end

  return V
end
