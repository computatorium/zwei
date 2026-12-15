local ICON <const> = "symbol:equal.square"
local NUMBER_ICON <const> = "symbol:number"
local CONVERT_ICON <const> = "symbol:arrow.left.arrow.right"
local CURRENCY_ICON <const> = "symbol:banknote"
local EXAMPLES <const> = "Try 5 km to mi, 180 cm in ft and in, or -40 °C"
local PAD_ICON <const> = "symbol:list.number"

local calc <const> = require "zwei.calc"
local function engine() return require "zwei.builtin.calc.parse", require "zwei.builtin.calc.format" end

local function copy(text) return function() zwei.clip.copy(text) end end

local function paste(text)
  return { "Paste", key = "cmd+enter", icon = "symbol:doc.on.clipboard", run = function()
    zwei.clip.copy(text, { paste = true })
  end }
end

local function row(id, title, subtitle, plain, icon)
  return { id = id, title = title, subtitle = subtitle, icon = icon or ICON, text = plain, action = "Copy",
           run = copy(plain), actions = { paste(plain) } }
end

local OFFLINE <const> = { title = "Exchange rates are unavailable", subtitle = "Check your internet connection, then try again",
                          icon = CURRENCY_ICON, disabled = "No exchange rates" }
local LOADING <const> = { title = "Getting exchange rates…", subtitle = "European Central Bank rates from api.frankfurter.dev",
                          icon = CURRENCY_ICON, disabled = "Loading" }

local function get_rates(ctx)
  local task = require("zwei.builtin.calc.rates").refresh()
  if not task then return end
  if ctx then ctx.set { LOADING } end
  return task:join()
end

local function others(rec, o, ctx)
  if rec.kind == "currency" then
    local Rates = require "zwei.builtin.calc.rates"
    if not rec.q.u[1].d.f then
      if not get_rates(ctx) or not rec.q.u[1].d.f then return { OFFLINE } end
    else
      Rates.refresh()
    end
  end
  local _, F = engine()
  local items = {}
  for _, a in ipairs(F.alternatives(rec, o)) do
    local it = row(a.id, a.title, a.name, a.plain, rec.q.u and CONVERT_ICON or NUMBER_ICON)
    it.keywords = { a.name }
    items[#items + 1] = it
  end
  return items
end

-- Pads: plain text files in <data>/pads, the last one used remembered in the calc store.

local function dir() return zwei.paths.data .. "/pads" end
local function file(name) return dir() .. "/" .. name .. ".txt" end
local function current() return zwei.store("calc").pad or "Scratch" end
local function write(name, text)
  local ok, err = zwei.fs.write(file(name), text, { atomic = true })
  if not ok then zwei.toast("Can't save the pad: " .. tostring(err), { kind = "error" }) end
  return ok
end

local unsaved <const> = {}
local function flush()
  for name, text in pairs(unsaved) do
    if write(name, text) then unsaved[name] = nil end
  end
end
local save_soon <const> = zwei.timer.debounce(1, flush)
local function clean(name) return name and name:gsub("[/:]", "-"):gsub("^[%s.]+", ""):gsub("%s+$", "") or "" end

local function open_pad(name, line)
  flush()
  name = name or current()
  local p = file(name)
  local text, err = unsaved[name], nil
  if text == nil and zwei.fs.exists(p) then text, err = zwei.fs.read(p) end
  if err then return zwei.toast("Can't open the pad: " .. tostring(err), { kind = "error" }) end
  zwei.store("calc").pad = name
  local state = { text = text or "" }
  if line then
    state.text = state.text .. ((state.text == "" or state.text:sub(-1) == "\n") and "" or "\n") .. line
    if write(name, state.text) then unsaved[name] = nil else unsaved[name] = state.text end
  end
  local Pad <const> = require "zwei.builtin.calc.pad"
  local Rates <const> = require "zwei.builtin.calc.rates"
  local ui <const> = zwei.ui
  local function calculate(force)
    local o = calc.options()
    state.rates = o.money and Rates.load()
    local due = o.money and Rates.due(force)
    state.r, state.fx = Pad.eval(state.text, o, due and "…" or Rates.due(true) and "—" or "Rate unavailable")
    return state.fx and due
  end
  local function update(force)
    if not calculate(force) or state.waiting then return end
    state.waiting = true
    Rates.refresh(force):join()
    state.waiting = false
    if not state.closed then calculate() end
  end
  local function edit(text)
    state.text, unsaved[name] = text, text
    save_soon()
    update()
  end
  zwei.push {
    title = name, icon = PAD_ICON, size = { 680, 420 },
    load = function(self)
      state.unwatch = zwei.option.watch("calc", function()
        update()
        if not state.closed then self:redraw() end
      end)
      update()
    end,
    ui = function()
      local retry = state.fx and not state.waiting and Rates.due(true)
      local status = state.rates and ("ECB rates · " .. state.rates.date) or "Getting exchange rates…"
      if retry then status = state.rates and ("Using saved " .. status) or "Couldn’t get exchange rates" end
      return ui.col { gap = 0, align = "fill",
        ui.pad { value = state.text, answers = state.r.lines, spans = state.r.spans, focus = true, grow = true, on = edit },
        ui.row { hidden = not state.fx, align = "center", pad = { 4, 16, 10, 16 },
          ui.text { status, style = "caption", color = "dim" }, ui.spacer {},
          retry and ui.button { "Retry", icon = "symbol:arrow.clockwise", style = "plain", color = "accent",
                                on = function() update(true) end } or false } }
    end,
    close = function()
      state.closed = true
      state.unwatch()
      flush()
    end,
  }
end

local function pads()
  flush()
  local items = {}
  for _, e in ipairs(zwei.fs.list(dir()) or {}) do
    local name = e.name:match("^(.+)%.txt$")
    if name and not e.dir then
      local sample = unsaved[name] or zwei.fs.read(e.path, { max = 4096 }) or ""
      local first = zwei.str.oneline(sample:match("[^\n]*%S[^\n]*") or "", 100)
      items[#items + 1] = {
        title = name, subtitle = first ~= "" and first or "Empty", icon = PAD_ICON, action = "Open",
        badge = name == current() and "Last Used" or nil, run = function() open_pad(name) end,
        actions = {
          { "Rename", icon = "symbol:pencil", run = function()
            zwei.ask("New name for " .. name, { default = name, ok = "Rename" }, function(to)
              to = clean(to)
              if to == "" or to == name then return end
              local moved, err = zwei.fs.move(file(name), file(to), { exclusive = true })
              if not moved then return zwei.toast(err and ("Can't rename: " .. err) or ("A pad named " .. to .. " exists"), { kind = "error" }) end
              unsaved[to], unsaved[name] = unsaved[name], nil
              if current() == name then zwei.store("calc").pad = to end
              zwei.refresh()
            end)
          end },
          { "Delete", icon = "symbol:trash", run = function()
            zwei.confirm("Delete " .. name .. "?", { ok = "Delete", danger = true }, function(yes)
              if yes then
                local ok, err = zwei.fs.trash(file(name))
                if not ok then return zwei.toast(err or "Can't move the pad to Trash", { kind = "error" }) end
                unsaved[name] = nil
                if current() == name then zwei.store("calc").pad = nil end
                zwei.refresh()
              end
            end)
          end },
        },
      }
    end
  end
  items[#items + 1] = { title = "New Pad", icon = "symbol:plus", action = "Create", run = function()
    zwei.ask("Pad name", { ok = "Create" }, function(name)
      name = clean(name)
      if name == "" then return end
      if not zwei.fs.exists(file(name)) then write(name, "") end
      open_pad(name)
    end)
  end }
  return items
end

local function open_pads()
  zwei.push { title = "Pads", icon = PAD_ICON, placeholder = "Search pads", items = pads }
end

local function uses_money(rec) return rec.kind == "currency" or (rec.r.src and rec.r.src.u and rec.r.src.u[1].d.cur) end

local function item(rec, o, rates)
  local money = uses_money(rec)
  local sub = rec.subtitle
  if money and rates then sub = (sub and sub .. " · " or "") .. "ECB rate of " .. tostring(rates.date) end
  local it = row("calc", rec.title, sub, rec.plain, money and CURRENCY_ICON or rec.q.u and CONVERT_ICON or ICON)
  it.score = 90
  it.actions[#it.actions + 1] = { "Open in Calculator", icon = PAD_ICON, run = function() open_pad(nil, rec.r.input) end }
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

---{ record } for text, or a row explaining why there is none, or nothing.
local function evaluate(text, ctx, o)
  local P, F = engine()
  local Rates = require "zwei.builtin.calc.rates"
  local X = require "zwei.builtin.calc.qty"
  local rates = o.money and Rates.load()
  local reads = X.rate_reads
  local ok, r, err = pcall(P.run, text, o)
  if not ok then
    zwei.log.warn("calc: " .. tostring(r))
    return nil
  end
  if o.money and err and err.rates then
    rates = get_rates(ctx)
    if not rates then return nil, OFFLINE end
    ok, r, err = pcall(P.run, text, o)
    if not ok then return nil end
    if err and err.rates then return nil, OFFLINE end
  elseif o.money and reads ~= X.rate_reads then
    Rates.refresh()
  end
  if not r then
    if err and err.dim then return nil, { title = err.title, subtitle = err.subtitle, icon = ICON, disabled = "Incompatible units" } end
    return nil
  end
  local fine, rec = pcall(F.result, r, o)
  if not fine then
    zwei.log.warn("calc: " .. tostring(rec))
    return nil
  end
  return rec, nil, rates
end

-- The last query and whether it showed a result, so highlighting needs no second evaluation.
local last = {}

local function query(text, ctx)
  local o = calc.options()
  last.text, last.shown, last.raw = text, false, nil
  local rec, why, rates = evaluate(text, ctx, o)
  if not rec then return { why } end
  if rec.r.trivial and not rec.alt then return {} end
  if rec.title:gsub("[%s,]", "") == text:gsub("[%s,]", "") then return {} end
  last.shown = true
  return { item(rec, o, rates), based(rec) }
end

local function spans(text)
  local s = text:match("^%s*(.-)$")
  if last.raw == text then return last.spans end
  local P = engine()
  local o = calc.options()
  local shown = last.shown
  if last.text ~= s then
    local ok, r = pcall(P.run, s, o)
    shown = ok and r ~= nil and (not r.trivial or r.alone)
  end
  last.raw, last.spans = text, shown and P.tokens(text, o) or nil
  return last.spans
end

local function conversion_query(text, ctx)
  if text == "" then return {} end
  local o = calc.options()
  local rec, why, rates = evaluate(text, ctx, o)
  last.text, last.shown, last.raw = text, rec ~= nil, nil
  if rec and rec.q.u then
    if rec.r.conv or rec.r.mixed then return { item(rec, o, rates) } end
    local items = others(rec, o, ctx)
    if #items > 0 then return items end
  end
  return { why or { title = "Enter a value and compatible units", subtitle = EXAMPLES, icon = CONVERT_ICON, disabled = EXAMPLES } }
end

local function open_converter()
  zwei.push { title = "Convert Units", placeholder = "Enter a value and unit", icon = CONVERT_ICON,
              empty = { title = "Convert Units", subtitle = EXAMPLES, icon = CONVERT_ICON }, query = conversion_query,
              spans = spans }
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
  spans = spans,
  teardown = flush,
  events = { ["zwei.quit"] = flush },
  commands = {
    { "Calculator", icon = PAD_ICON, subtitle = "A pad that works out each line as you type",
      keywords = { "pad", "notepad", "soulver", "numi", "math" }, run = function() open_pad() end,
      drill = open_pads, drill_title = "Pads", actions = { { "Pads…", icon = "symbol:folder", run = open_pads } } },
    { "Convert Units", icon = CONVERT_ICON, subtitle = "Length, area, volume, mass, temperature, speed, data, energy and more",
      keywords = { "calculator", "unit conversion" }, run = open_converter, drill = open_converter, drill_title = "Convert Units" },
  },
  sources = {
    { name = "calc", title = "Calculator", icon = ICON, min_query = 1, query = query, frecency = false, weight = 1.5 },
  },
}
