-- Calculator pad: evaluate a document line by line with shared variables, line references and block totals.
local P <const> = require "zwei.builtin.calc.parse"
local F <const> = require "zwei.builtin.calc.format"
local X <const> = require "zwei.builtin.calc.qty"

local M = {}

local AGG <const> = { sum = "sum", total = "sum", average = "avg", avg = "avg" }

-- Heading, or a label, an expression and a comment, with the expression's byte offset in the line.
local function split(line)
  if line:find("^%s*#") then return { heading = true } end
  local c = line:find("//", 1, true)
  local body = c and line:sub(1, c - 1) or line
  local label = body:match("^%s*%a[^:]-:%s+")
  local off = label and #label + 1 or 1
  return { expr = body:sub(off), off = off, comment = c }
end

local function total(list)
  local a = list[1]
  if not a then return P.Q(0) end
  for k = 2, #list do
    local ok, q = pcall(X.add, a, list[k], 1)
    if not ok then return { n = 0, bad = "Can't add these units" } end
    a = q
  end
  return a
end

local function why(r, err, expr, o)
  if type(err) == "table" then
    if err.dim then return err.title end
    if err.rates then return "No exchange rates yet" end
  end
  if r then
    local n = r.q and r.q.n
    if n and n == n and math.abs(n) ~= math.huge then return "Can't show this result that way" end
    return expr:find("/", 1, true) and "Division by zero" or "Not a finite number"
  end
  local _, unknown, ops = P.tokens(expr, o)
  if #unknown == 1 and ops > 0 then return "Unknown name " .. unknown[1] end
end

---Evaluate a pad: { lines = { { kind, text?, plain?, err? } }, spans = { { i, j, kind } } }.
---Kinds: blank, heading, comment, prose, result, error, def. Never raises.
function M.eval(text, o)
  o = o or {}
  local res, block, last, cache = {}, {}, nil, {}
  local function special(k)
    if k == "prev" then return last end
    local agg = AGG[k]
    if agg then
      local t = cache[agg]
      if not t then
        t = total(block)
        if agg == "avg" and not t.bad then t = #block > 0 and P.Q(t.n / #block, t.u, t.pct) or P.Q(0) end
        cache[agg] = t
      end
      return t
    end
    local n = k:match("^line(%d+)$")
    return n and res[tonumber(n)] or nil
  end
  local env = { vars = setmetatable({}, { __index = function(_, k) return special(k) end }), funcs = {} }
  local po = setmetatable({ env = env }, { __index = o })
  local lines, spans, pos = {}, {}, 1
  for line in ((text or "") .. "\n"):gmatch("([^\n]*)\n") do
    local n, start = #lines + 1, pos
    pos = pos + #line + 1
    local L = { kind = "blank" }
    lines[n], cache = L, {}
    local sp = not line:find("^%s*$") and split(line)
    if not sp or sp.heading then
      block = {}
      if sp then L.kind = "heading" end
    else
      if sp.comment then spans[#spans + 1] = { start + sp.comment - 1, start + #line - 1, "comment" } end
      local expr = sp.expr
      if not expr:find("%S") then
        L.kind = "comment"
      else
        local ok, r, err = pcall(P.run, expr, po)
        if not ok then
          zwei.log.warn("calc pad: " .. tostring(r))
          r, err = nil, nil
        end
        if r and r.def then
          L.kind = "def"
        elseif r and r.q then
          local fine, rec = pcall(F.result, r, o)
          if not fine then rec = nil end
          if rec then
            L.kind, L.text, L.plain = "result", rec.title, rec.plain
            res[n], last = r.q, r.q
            if not AGG[expr:lower():match("^%s*(.-)%s*$")] then block[#block + 1] = r.q end
          else
            L.kind, L.err = "error", why(r, nil, expr, po)
          end
        else
          L.err = why(nil, err, expr, po)
          L.kind = L.err and "error" or "prose"
        end
        if L.kind ~= "prose" then
          local base = start + sp.off - 2
          for _, s in ipairs((P.tokens(expr, po))) do spans[#spans + 1] = { base + s[1], base + s[2], s[3] } end
        end
      end
    end
  end
  return { lines = lines, spans = spans }
end

return M
