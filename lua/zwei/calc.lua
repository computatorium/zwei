-- zwei.calc: evaluate calculator text the way the launcher does, without touching the network.

local M = {}

local function opt(key, default)
  local ok, v = pcall(zwei.option.get, "calc." .. key)
  if ok and v ~= nil then return v end
  return default
end

---Options for the engine from the calc settings.
function M.options()
  return { places = opt("precision", 10), group = opt("grouping", true), dec = opt("decimal", "dot") == "comma" and "," or ".",
           money = opt("currency", true) }
end

---Evaluate `expr`: { value, unit?, title, plain, short, subtitle?, kind } or nil and a reason.
---`opts.env = { vars = {}, funcs = {} }` keeps variables, functions and `ans` between calls.
function M.eval(expr, opts)
  if type(expr) ~= "string" then return nil, "Pass the expression as a string" end
  local P, F = require "zwei.builtin.calc.parse", require "zwei.builtin.calc.format"
  require("zwei.builtin.calc.rates").load()
  local o = M.options()
  for k, v in pairs(opts or {}) do o[k] = v end
  local ok, r, err = pcall(P.run, expr, o)
  if not ok then return nil, tostring(r) end
  if not r then return nil, err and (err.title or err.rates and "No exchange rates yet") or nil end
  if r.def then return { title = r.def, plain = r.def, short = r.def, kind = "function" } end
  local rec = F.result(r, o)
  if not rec then return nil end
  return { value = rec.value, unit = rec.unit, title = rec.title, plain = rec.plain, short = rec.short,
           subtitle = rec.subtitle, kind = rec.kind }
end

---Evaluate a calculator pad, one result per line: { lines = { { kind, text?, plain?, err? } }, spans }.
function M.pad(text, opts)
  require("zwei.builtin.calc.rates").load()
  local o = M.options()
  for k, v in pairs(opts or {}) do o[k] = v end
  return require("zwei.builtin.calc.pad").eval(text, o)
end

return M
