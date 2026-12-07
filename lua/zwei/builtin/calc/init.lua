local ICON <const> = "symbol:equal.square"
local NUMBER_ICON <const> = "symbol:number"
local CONVERT_ICON <const> = "symbol:arrow.left.arrow.right"
local EXAMPLES <const> = "Try 5 km to mi or -40 °C"

local env = setmetatable({ pi = math.pi, e = math.exp(1), tau = 2 * math.pi, inf = math.huge }, { __index = math })
env.sqrt, env.ln, env.log10, env.round = math.sqrt, math.log, function(x) return math.log(x, 10) end,
  function(x, n) local m = 10 ^ (n or 0) return math.floor(x * m + 0.5) / m end

local TEMPERATURE <const> = { c = true, f = true, k = true }
local DATA <const> = { B = 1, kB = 1e3, MB = 1e6, GB = 1e9, TB = 1e12, KiB = 1024, MiB = 1048576, GiB = 1073741824 }
local DATA_KEYS <const> = {}
for unit in pairs(DATA) do DATA_KEYS[unit:lower()] = unit end

local UNITS <const> = {
  temperature = TEMPERATURE,
  length = { m = 1, km = 1000, cm = 0.01, mm = 0.001, mi = 1609.344, yd = 0.9144, ft = 0.3048, ["in"] = 0.0254, nmi = 1852 },
  mass = { kg = 1, g = 0.001, mg = 1e-6, lb = 0.45359237, oz = 0.028349523125, t = 1000, st = 6.35029318 },
  volume = { l = 1, ml = 0.001, gal = 3.785411784, qt = 0.946352946, pt = 0.473176473, cup = 0.2365882365, floz = 0.0295735295625 },
  time = { s = 1, ms = 0.001, min = 60, h = 3600, d = 86400, wk = 604800, yr = 31557600 },
  data = DATA,
  speed = { ["m/s"] = 1, ["km/h"] = 1 / 3.6, mph = 0.44704, kn = 0.514444 },
}

local function fmt(x)
  if x ~= x then return nil end
  if math.abs(x) >= 1e15 or (x ~= 0 and math.abs(x) < 1e-6) then return string.format("%.6g", x) end
  local p = zwei.opt.calc.precision
  local s = string.format("%." .. p .. "f", x):gsub("(%..-)0+$", "%1"):gsub("%.$", "")
  local int, frac = s:match("^(-?%d+)(.*)$")
  if zwei.opt.calc.grouping and int and #int > 4 then
    int = int:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^(-?),", "%1")
  end
  return (int or s) .. (frac or "")
end

local function temperature(v, from, to)
  local c = from == "c" and v or from == "f" and (v - 32) * 5 / 9 or v - 273.15
  return to == "c" and c or to == "f" and c * 9 / 5 + 32 or c + 273.15
end

local function unit_key(unit)
  local key = (unit:gsub("^°([cCfFkK])$", "%1")):lower()
  return DATA_KEYS[key] or key
end

local function unit_set(unit)
  for _, units in pairs(UNITS) do
    if units[unit] then return units end
  end
end

local function ungroup(number)
  if not number:find(",", 1, true) then return number end
  local first, groups, tail = number:match("^([+-]?%d%d?%d?)([,%d]+)(.*)$")
  if not first or groups:gsub(",%d%d%d", "") ~= "" or tail:find(",", 1, true) then return nil end
  if tail ~= "" and not tail:match("^[.eE]") then return nil end
  return first .. groups:gsub(",", "") .. tail
end

local function quantity(number, unit)
  local digits = number and ungroup(number)
  local v = digits and tonumber(digits)
  if not v or math.abs(v) == math.huge then return nil end
  local from = unit_key(unit)
  local units = unit_set(from)
  if units then return v, from, units end
end

local QUANTITY <const> = "^%s*([%d.,eE+-]+)%s*([^%d%s]+)"
local function convert(text)
  local number, unit, op, target = text:match(QUANTITY .. "%s+(%a+)%s+(%S+)%s*$")
  if not op then return nil end
  op = op:lower()
  if op ~= "to" and op ~= "in" then return nil end
  local v, from, units = quantity(number, unit)
  local to = unit_key(target)
  if units and units[to] then return v, from, to, units end
end

local function radix(n, base, prefix)
  local sign = n < 0 and "-" or ""
  local magnitude = n < 0 and -n or n
  if base == 16 then return sign .. prefix .. string.format("%X", magnitude) end
  local digits = ""
  repeat
    digits = (magnitude & 1) .. digits
    magnitude = magnitude >> 1
  until magnitude == 0
  return sign .. prefix .. digits
end

local function based(sign, digits, base, prefix)
  digits = digits:upper():gsub("^0+", "")
  if digits == "" then return 0 end
  local n = tonumber(digits, base)
  if sign == "-" then n = -n end
  if radix(n, base, prefix) == (sign == "-" and "-" or "") .. prefix .. digits then return n end
end

local function ungroup_expression(expr)
  local calls, invalid = {}, false
  local normalized = expr:gsub("([^()]*)([()]?)", function(chunk, paren)
    local args = calls[#calls]
    if paren == "(" then
      calls[#calls + 1] = chunk:match("%f[%w_][%a_][%w_]*%s*$") ~= nil
    elseif paren == ")" then
      calls[#calls] = nil
    end
    -- At a call's argument level, commas separate arguments.
    if not args then
      chunk = chunk:gsub("()([%w_.,]+)", function(start, token)
        if not token:find(",", 1, true) then return token end
        local exponent = chunk:sub(1, start - 1):match("([%w_.,]+)[+-]$")
        local digits = ungroup(token)
        if not digits or (exponent and exponent:match("^[%d.,]*%d[%d.,]*[eE]$")) then invalid = true end
        return digits
      end)
    end
    return chunk .. paren
  end)
  if not invalid then return normalized end
end

local function evaluate(text)
  local expr = text:gsub("×", "*"):gsub("÷", "/")
  if expr:find(",", 1, true) then
    expr = ungroup_expression(expr)
    if not expr then return nil end
  end
  expr = expr:gsub("(%d+%.?%d*)%%", "(%1/100)")
  local sign, digits = expr:match("^%s*([+-]?)0[xX](%x+)%s*$")
  if digits then return based(sign, digits, 16, "0x"), true end
  sign, digits = expr:match("^%s*([+-]?)0[bB]([01]+)%s*$")
  if digits then return based(sign, digits, 2, "0b"), true end
  if not expr:find("[%d)]") or expr:find("[=;{}%[%]\"'`]") or expr:find("%a%a%a%a%a%a%a") then return nil end
  local f = load("return " .. expr, "=calc", "t", env)
  if not f then return nil end
  local ok, v = pcall(f)
  if ok and type(v) == "number" and v == v then return v end
end

local function result(id, shown, subtitle, raw, icon)
  return {
    id = id, title = shown, subtitle = subtitle, icon = icon or ICON, text = raw, action = "Copy",
    run = function() zwei.clip.set(raw) zwei.toast("Copied " .. shown) end,
    actions = { { "Paste", key = "cmd+enter", icon = "symbol:doc.on.clipboard", run = function()
      zwei.hide()
      zwei.clip.paste(raw)
    end } },
  }
end

local function unit_label(unit, units)
  return units == TEMPERATURE and unit:upper() or unit
end

local function converted(id, v, from, to, units, subtitle)
  local value = v
  if from ~= to then
    value = units == TEMPERATURE and temperature(v, from, to) or v * (units[from] / units[to])
  end
  local shown = fmt(value)
  if not shown or math.abs(value) == math.huge then return nil end
  local unit = unit_label(to, units)
  return result(id, shown .. " " .. unit, subtitle or unit, shown:gsub(",", ""), CONVERT_ICON)
end

local function targets(v, from, units, skip)
  local names = {}
  for to in pairs(units) do
    if to ~= from and to ~= skip then names[#names + 1] = to end
  end
  table.sort(names)
  local items = {}
  for _, to in ipairs(names) do
    local item = converted(to:lower(), v, from, to, units)
    if item then items[#items + 1] = item end
  end
  return items
end

local function conversion(text, v, from, to, units)
  local item = converted("calc", v, from, to, units, text)
  if not item then return nil end
  item.score = 90
  item.drill_title = "Convert to Other Units"
  item.drill = function()
    zwei.push { title = "Other Units", placeholder = "Filter units", icon = CONVERT_ICON,
                items = targets(v, from, units, to) }
  end
  return item
end

local function format_item(id, name, value)
  local item = result(id, value, name, value, NUMBER_ICON)
  item.keywords = { name }
  return item
end

local function hex_item(n, id)
  return format_item(id, "Hexadecimal", radix(n, 16, "0x"))
end

local function formats(v)
  local n = math.tointeger(v)
  local decimal = tostring(n or v)
  local items = { format_item("decimal", "Decimal", decimal) }
  if n then
    local bin = radix(n, 2, "0b")
    items[#items + 1] = hex_item(n, "hex")
    items[#items + 1] = format_item("binary", "Binary", bin)
  else
    local scientific = string.format("%.15e", v):gsub("(%..-)0+e", "%1e"):gsub("%.e", "e")
    items[#items + 1] = format_item("scientific", "Scientific Notation", scientific)
  end
  return items
end

local function query(text)
  if not text:find("%d") and not text:find("pi") then return {} end
  local v, from, to, units = convert(text)
  if v then return { conversion(text, v, from, to, units) } end
  local based_literal
  v, based_literal = evaluate(text)
  if not v or tostring(v) == text:gsub("%s", "") then return {} end
  local item = result("calc", fmt(v), text, tostring(v))
  item.score = 90
  if math.abs(v) < math.huge then
    item.drill_title = "Number Formats"
    item.drill = function()
      zwei.push { title = "Number Formats", placeholder = "Filter formats", icon = NUMBER_ICON, items = formats(v) }
    end
  end
  local hex = (based_literal or (math.type(v) == "integer" and v > 9)) and hex_item(v) or nil
  return { item, hex }
end

local function conversion_query(text)
  if text == "" then return {} end
  local v, from, to, units = convert(text)
  if v then
    local item = conversion(text, v, from, to, units)
    if item then return { item } end
  else
    v, from, units = quantity(text:match(QUANTITY .. "%s*$"))
    if v then
      local items = targets(v, from, units)
      if #items > 0 then return items end
    end
  end
  return { { title = "Enter a value and compatible units", subtitle = EXAMPLES, icon = CONVERT_ICON,
             disabled = EXAMPLES } }
end

local function open_converter()
  zwei.push { title = "Convert Units", placeholder = "Enter a value and unit", icon = CONVERT_ICON,
              empty = { title = "Convert Units", subtitle = EXAMPLES, icon = CONVERT_ICON },
              query = conversion_query }
end

return {
  name = "calc", title = "Calculator", icon = "symbol:plus.forwardslash.minus", order = 22,
  options = {
    { "precision", 10, min = 0, max = 15, title = "Decimal Places", group = "Format" },
    { "grouping", true, title = "Thousands Separators", group = "Format" },
  },
  commands = {
    { "Convert Units", icon = CONVERT_ICON, subtitle = "Length, temperature, mass, volume, time, data and speed",
      keywords = { "calculator", "unit conversion" }, run = open_converter,
      drill = open_converter, drill_title = "Convert Units" },
  },
  sources = {
    { name = "calc", title = "Calculator", icon = ICON, min_query = 1, query = query, frecency = false, weight = 1.5 },
  },
}
