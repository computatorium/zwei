local N <const> = _zwei_native

local M = {}

local function node(t, spec, props, extra)
  if type(spec) ~= "table" then spec = { spec } end
  local n = { t = t, p = {}, spec = spec }
  for _, k in ipairs(props) do
    if spec[k] ~= nil then n.p[k] = spec[k] end
  end
  for _, k in ipairs { "w", "h", "grow", "hidden", "tip", "opacity" } do
    if spec[k] ~= nil then n.p[k] = spec[k] end
  end
  for k, v in pairs(extra or {}) do n[k] = v end
  return n
end

local function kids(spec)
  local out = {}
  for _, c in ipairs(spec) do
    if c then out[#out + 1] = type(c) == "string" and M.text(c) or c end
  end
  return out
end

local function read(bind)
  if type(bind) == "string" then return N.opt_get(bind) end
  return bind[1][bind[2]]
end

local function write(bind, v)
  if type(bind) == "string" then
    zwei.option.set(bind, v)
  else
    bind[1][bind[2]] = v
  end
end

M.read, M.write = read, write

function M.col(spec)
  local n = node("vstack", spec, { "gap", "pad", "align", "equal" })
  n.c = kids(spec)
  return n
end

function M.row(spec)
  local n = node(spec.wrap and "wrap" or "hstack", spec, { "gap", "pad", "align", "equal" })
  n.c = kids(spec)
  return n
end

function M.card(spec)
  local n = node("card", spec, { "style", "radius", "gap", "pad", "color", "axis", "align" })
  n.c = kids(spec)
  return n
end

function M.glass(spec)
  spec.style = spec.style or "glass"
  return M.card(spec)
end

function M.scroll(spec)
  local n = node("scroll", spec, { "gap", "pad" })
  n.c = kids(spec)
  return n
end

function M.section(spec)
  local c = { gap = spec.gap or 6, align = "fill" }
  if spec.title then c[1] = M.text { spec.title, style = "label" } end
  for _, ch in ipairs(spec) do c[#c + 1] = ch end
  return M.col(c)
end

function M.text(spec)
  if type(spec) ~= "table" then spec = { tostring(spec) } end
  local n = node("text", spec, { "style", "size", "weight", "color", "lines", "align", "selectable" })
  n.p.text = tostring(spec[1] or "")
  return n
end

function M.icon(spec)
  if type(spec) ~= "table" then spec = { spec } end
  local n = node("icon", spec, { "size", "color" })
  n.p.icon = spec[1]
  return n
end

function M.spacer(spec) return node("spacer", spec or {}, {}) end
function M.divider() return node("divider", {}, {}) end

function M.button(spec)
  if type(spec) ~= "table" then spec = { spec } end
  local n = node("button", spec, { "icon", "style", "size", "color", "disabled", "enabled", "icon_size" },
                 { on = spec.on, menu = spec.menu })
  n.p.title = spec[1] or ""
  return n
end

local function labelled(label, control, spec)
  if not label then return control end
  return M.row { gap = 12, align = "center", grow = spec.grow,
    M.text { label, color = spec.disabled and "faint" or nil }, M.spacer { grow = true }, control }
end

function M.toggle(spec)
  local n = node("toggle", spec, { "size", "enabled" }, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

function M.slider(spec)
  local n = node("slider", spec, { "min", "max", "step", "enabled" }, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  if not spec.w then n.p.w = 160 end
  if spec[1] then
    local v = spec.value
    if spec.bind then v = read(spec.bind) end
    local shown = spec.format and spec.format(v) or (v and (math.type(v) == "float" and string.format("%.2f", v) or v))
    return M.row { gap = 10, align = "center",
      M.text { spec[1] }, M.spacer { grow = true }, n, M.text { tostring(shown or ""), style = "digits", color = "dim", w = 52, align = "right" } }
  end
  return n
end

function M.picker(spec)
  local t = spec.style == "segmented" and "segmented" or "picker"
  local n = node(t, spec, { "size", "enabled", "choice_titles" }, { bind = spec.bind, change = spec.on })
  n.p.options = spec.choices or spec.options or {}
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

function M.segmented(spec)
  spec.style = "segmented"
  return M.picker(spec)
end

function M.field(spec)
  if type(spec) ~= "table" then spec = { placeholder = spec } end
  local n = node("field", spec, { "placeholder", "size", "mono", "enabled", "submit_on_return" },
                 { bind = spec.bind, change = spec.change, submit = spec.on })
  n.p.value = spec.value
  if not spec.w and not spec.grow then n.p.grow = true end
  return n
end

function M.editor(spec)
  local n = node("editor", spec, { "editable" }, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value or spec[1]
  return n
end

---Calculator pad: `{ value =, answers = { { text?, plain?, err? } }, spans = { { i, j, kind } }, on = fn(text) }`.
function M.pad(spec)
  local n = node("pad", spec, { "focus" }, { change = spec.on })
  n.p.value, n.p.answers = spec.value or "", spec.answers or {}
  n.p.spans = require("zwei.spans").flat(n.p.value, spec.spans)
  return n
end

function M.stepper(spec)
  local n = node("stepper", spec, { "min", "max", "step", "unit", "enabled", "integer" }, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

function M.duration(spec)
  local n = node("duration", spec, { "enabled" }, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

local SOURCES <const> = {
  sound = function() return zwei.audio.sounds() end,
  app = function()
    local out = {}
    for _, a in ipairs(zwei.app.list()) do out[#out + 1] = a.name end
    return out
  end,
}

function M.option(key, extra)
  local o = N.opt_describe(key)
  local spec = { o.title, bind = key, enabled = o.editable ~= false }
  for k, v in pairs(extra or {}) do spec[k] = v end
  local t = o.type
  if t == "bool" then return M.toggle(spec) end
  if t == "enum" then
    spec.choices, spec.choice_titles = o.choices, o.choice_titles
    return M.picker(spec)
  end
  if t == "multiselect" then
    local selected = read(spec.bind)
    local section = { title = spec[1] }
    for _, choice in ipairs(o.choices) do
      section[#section + 1] = M.toggle {
        o.choice_titles[choice] or choice, enabled = spec.enabled, size = spec.size,
        value = zwei.tbl.index(selected, choice) ~= nil,
        on = function(checked)
          local updated = {}
          for _, id in ipairs(read(spec.bind)) do
            if id ~= choice then updated[#updated + 1] = id end
          end
          if checked then updated[#updated + 1] = choice end
          write(spec.bind, updated)
          if spec.on then spec.on(updated) end
        end,
      }
    end
    return M.section(section)
  end
  if t == "int" or (t == "number" and not (o.min and o.max and o.max - o.min <= 2)) then
    spec.min, spec.max, spec.step, spec.unit, spec.integer = o.min, o.max, o.step or 1, o.unit, t == "int"
    return M.stepper(spec)
  end
  if t == "number" then
    spec.min, spec.max, spec.step = o.min, o.max, o.step or ((o.max - o.min) / 100)
    return M.slider(spec)
  end
  if t == "duration" then return M.duration(spec) end
  if t == "color" then return M.color(spec) end
  if t == "hotkey" then return M.hotkey(spec) end
  if SOURCES[t] then
    spec.choices = SOURCES[t]()
    table.insert(spec.choices, 1, "")
    return M.picker(spec)
  end
  local value = type(o.value) == "table" and zwei.json.encode(o.value) or tostring(o.value or "")
  if t == "list" and type(o.value) == "table" and next(o.value) == nil then value = "[]" end
  local field = M.field { value = value,
                          enabled = spec.enabled, on = function(v) write(spec.bind, v) end, w = spec.w or 200 }
  return labelled(spec[1], field, spec)
end

function M.progress(spec)
  if type(spec) ~= "table" then spec = { spec } end
  local n = node("progress", spec, { "ring" })
  n.p.value = spec[1]
  return n
end

function M.hotkey(spec)
  local n = node("key", spec, {}, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

function M.color(spec)
  local n = node("color", spec, {}, { bind = spec.bind, change = spec.on })
  n.p.value = spec.value
  return labelled(spec[1], n, spec)
end

function M.canvas(spec)
  local handlers = {}
  for _, k in ipairs { "draw", "update", "mousepressed", "mousereleased", "mousemoved", "wheelmoved", "keypressed",
                       "dropped", "zoomed", "mouseleft" } do
    handlers[k] = spec[k]
  end
  local n = node("canvas", spec, { "animate", "focus" }, handlers)
  n.p.keyboard = spec.keypressed ~= nil or spec.focus == true
  return n
end

function M.ring(spec)
  local size = spec.size or 96
  return M.canvas { w = size, h = size, draw = function(w, h)
    local gfx = zwei.gfx
    local r = math.min(w, h) / 2 - (spec.width or size * 0.07) / 2 - 1
    gfx.ring(w / 2, h / 2, r, spec[1] or 0, { width = spec.width or size * 0.07, color = spec.color })
    if spec.label then
      gfx.color(spec.label_color or "text")
      gfx.font(spec.label_size or size * 0.2, "medium", "rounded")
      gfx.text(spec.label, 0, h / 2, { w = w, align = "center", valign = "middle" })
    end
  end }
end

function M.key(chord)
  return M.text { zwei.key.display and zwei.key.display(chord) or chord, style = "mono", color = "dim" }
end

function M.build(root)
  local nodes, count = {}, 0
  local function walk(n)
    if type(n) == "string" then n = M.text(n) end
    if type(n) ~= "table" or not n.t then return nil end
    count = count + 1
    local id = count
    local out = { t = n.t, id = id }
    for k, v in pairs(n.p) do out[k] = v end
    if n.bind then out.value = read(n.bind) end
    if n.menu then out.menu = true end
    if n.c then
      local c = {}
      for _, ch in ipairs(n.c) do
        local x = walk(ch)
        if x then c[#c + 1] = x end
      end
      out.c = c
    end
    nodes[id] = n
    return out
  end
  return walk(root), nodes
end

return M
