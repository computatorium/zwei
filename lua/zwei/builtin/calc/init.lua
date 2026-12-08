local ICON <const> = "symbol:equal.square"
local NUMBER_ICON <const> = "symbol:number"
local CONVERT_ICON <const> = "symbol:arrow.left.arrow.right"
local CURRENCY_ICON <const> = "symbol:banknote"
local EXAMPLES <const> = "Try 5 km to mi, 180 cm in ft and in, or -40 °C"

local calc <const> = require "zwei.calc"
local function engine() return require "zwei.builtin.calc.parse", require "zwei.builtin.calc.format" end

local function copy(text)
  return function()
    zwei.clip.set(text)
    zwei.toast("Copied " .. text)
  end
end

local function paste(text)
  return { "Paste", key = "cmd+enter", icon = "symbol:doc.on.clipboard", run = function()
    zwei.hide()
    zwei.clip.paste(text)
  end }
end

local function row(id, title, subtitle, plain, icon)
  return { id = id, title = title, subtitle = subtitle, icon = icon or ICON, text = plain, action = "Copy",
           run = copy(plain), actions = { paste(plain) } }
end

local function others(rec, o)
  local _, F = engine()
  local items = {}
  for _, a in ipairs(F.alternatives(rec, o)) do
    local it = row(a.id, a.title, a.name, a.plain, rec.q.u and CONVERT_ICON or NUMBER_ICON)
    it.keywords = { a.name }
    items[#items + 1] = it
  end
  return items
end

local function item(rec, o, rates)
  local money = rec.kind == "currency" or (rec.r.src and rec.r.src.u and rec.r.src.u[1].d.cur)
  local sub = rec.subtitle
  if money and rates then sub = (sub and sub .. " · " or "") .. "ECB rate of " .. tostring(rates.date) end
  local it = row("calc", rec.title, sub, rec.plain, money and CURRENCY_ICON or rec.q.u and CONVERT_ICON or ICON)
  it.score = 90
  if rec.short ~= rec.plain then
    table.insert(it.actions, 1, { "Copy with Unit", icon = "symbol:doc.on.doc", run = copy(rec.short) })
  end
  if rec.title ~= rec.plain and rec.title ~= rec.short then
    table.insert(it.actions, 1, { "Copy as Shown", icon = "symbol:textformat", run = copy(rec.title) })
  end
  local units = rec.q.u ~= nil
  it.drill_title = units and "Convert to Other Units" or "Number Formats"
  it.drill = function()
    zwei.push { title = units and "Other Units" or "Number Formats", placeholder = units and "Filter units" or "Filter formats",
                icon = units and CONVERT_ICON or NUMBER_ICON, items = others(rec, o) }
  end
  return it
end

local function based(rec)
  local base = rec.r.p and rec.r.p.base
  if not base or base == 10 or rec.q.u then return nil end
  local _, F = engine()
  local s = F.radix(rec.q.n, base)
  if not s or s == rec.title then return nil end
  local it = row("based", s, ({ [16] = "Hexadecimal", [2] = "Binary", [8] = "Octal" })[base], s, NUMBER_ICON)
  it.score = 89
  return it
end

local OFFLINE <const> = { title = "Exchange rates are unavailable", subtitle = "Check your internet connection, then try again",
                          icon = CURRENCY_ICON, disabled = "No exchange rates" }
local LOADING <const> = { title = "Getting exchange rates…", subtitle = "European Central Bank rates from api.frankfurter.dev",
                          icon = CURRENCY_ICON, disabled = "Loading" }

---{ record } for text, or a row explaining why there is none, or nothing.
local function evaluate(text, ctx, o)
  local P, F = engine()
  local Rates = require "zwei.builtin.calc.rates"
  local rates = o.money and Rates.load()
  local ok, r, err = pcall(P.run, text, o)
  if not ok then
    zwei.log.warn("calc: " .. tostring(r))
    return nil
  end
  if not r and err and err.rates and o.money then
    if ctx then ctx.set { LOADING } end
    rates = Rates.get()
    if not rates then return nil, OFFLINE end
    r, err = P.run(text, o)
  end
  if not r then
    if err and err.dim then return nil, { title = err.title, subtitle = err.subtitle, icon = ICON, disabled = "Incompatible units" } end
    return nil
  end
  if o.money and rates then Rates.get() end
  return F.result(r, o), nil, rates
end

local function query(text, ctx)
  local o = calc.options()
  local rec, why, rates = evaluate(text, ctx, o)
  if not rec then return { why } end
  if rec.r.trivial and not rec.alt then return {} end
  if rec.title:gsub("[%s,]", "") == text:gsub("[%s,]", "") then return {} end
  return { item(rec, o, rates), based(rec) }
end

local function conversion_query(text, ctx)
  if text == "" then return {} end
  local o = calc.options()
  local rec, why, rates = evaluate(text, ctx, o)
  if rec and rec.q.u then
    if rec.r.conv or rec.r.mixed then return { item(rec, o, rates) } end
    local items = others(rec, o)
    if #items > 0 then return items end
  end
  return { why or { title = "Enter a value and compatible units", subtitle = EXAMPLES, icon = CONVERT_ICON, disabled = EXAMPLES } }
end

local function open_converter()
  zwei.push { title = "Convert Units", placeholder = "Enter a value and unit", icon = CONVERT_ICON,
              empty = { title = "Convert Units", subtitle = EXAMPLES, icon = CONVERT_ICON }, query = conversion_query }
end

return {
  name = "calc", title = "Calculator", icon = "symbol:plus.forwardslash.minus", order = 22,
  options = {
    { "precision", 10, min = 0, max = 15, title = "Decimal Places", group = "Format" },
    { "grouping", true, title = "Thousands Separators", group = "Format" },
    { "decimal", "dot", choices = { { value = "dot", title = "1,234.5" }, { value = "comma", title = "1.234,5" } },
      title = "Decimal Separator", group = "Format" },
    { "currency", true, title = "Convert Currencies (rates from api.frankfurter.dev)", group = "Currency" },
  },
  commands = {
    { "Convert Units", icon = CONVERT_ICON, subtitle = "Length, area, volume, mass, temperature, speed, data, energy and more",
      keywords = { "calculator", "unit conversion" }, run = open_converter, drill = open_converter, drill_title = "Convert Units" },
  },
  sources = {
    { name = "calc", title = "Calculator", icon = ICON, min_query = 1, query = query, frecency = false, weight = 1.5 },
  },
}
