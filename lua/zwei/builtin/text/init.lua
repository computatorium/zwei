local str <const> = zwei.str
local TEXT_ICON <const> = "symbol:textformat"
local BASE64_ICON <const> = "symbol:lock.doc"
local TRANSFORM_ICON <const> = "symbol:wand.and.stars"

local function count(s)
  local lines = select(2, s:gsub("\n", "")) + 1
  local words = select(2, s:gsub("\194\160", " "):gsub("%S+", ""))
  return str.join(" · ", str.plural(str.len(s), "character"), str.plural(words, "word"), str.plural(lines, "line"))
end

local function decode64(s)
  s = s:gsub("[ \t\r\n]", "")
  if s == "" or #s % 4 ~= 0 or not s:match("^[A-Za-z0-9+/]+=?=?$") then
    return nil, "Enter standard Base64 with correct padding"
  end
  local out = str.unb64(s)
  if str.b64(out) ~= s then return nil, "Enter standard Base64 with correct padding" end
  if not utf8.len(out) or out:find("\0", 1, true) then
    return nil, "Decoded data is binary. The clipboard requires UTF-8 text without NUL bytes."
  end
  return out
end

local CASE <const> = {
  { "Uppercase", "textformat.size.larger", function(s) return str.case(s, "upper") end },
  { "Lowercase", "textformat.size.smaller", function(s) return str.case(s, "lower") end },
  { "Title Case", "textformat", function(s) return str.case(s, "title") end },
  { "Trim Whitespace", "scissors", str.trim },
  { "Slug", "link", str.slug },
  { "Reverse", "arrow.left.arrow.right", str.reverse },
}
local URL <const> = {
  { "URL Encode", "percent", zwei.url.encode },
  { "URL Decode", "percent", zwei.url.unescape },
}
local BASE64 <const> = {
  { "Base64 Encode", "lock", str.b64 },
  { "Base64 Decode", "lock.open", decode64 },
}
local INSPECT <const> = {
  { "Format JSON", "curlybraces", zwei.json.format },
  { "SHA-256", "number", str.hash },
  { "Count", "number", count, show = true },
}

local function transform(op, input, paste)
  local function fail(msg)
    zwei.toast(msg, { kind = "error" })
    return false
  end
  if type(input) ~= "string" or input == "" then return fail("No text to transform") end
  local ok, out, err = pcall(op[3], input)
  if not ok then return fail("Could not " .. op[1]:lower() .. " the text") end
  if not out then return fail(err or ("Could not " .. op[1]:lower() .. " the text")) end
  if not utf8.len(out) or out:find("\0", 1, true) then return fail("Result cannot be copied as text") end
  if op.show then
    zwei.largetype(out)
    return true
  end
  if not zwei.clip.set(out) then return fail("Could not copy the result") end
  if paste then
    zwei.hide()
    zwei.clip.paste()
  else
    zwei.toast("Result copied")
  end
  return true
end

local actions = {
  { "Copy Text", accepts = { "text" }, icon = "symbol:doc.on.doc",
    run = function(p) return zwei.clip.copy(p.text, { toast = "text" }) end },
  { "Show in Large Type", accepts = { "text" }, icon = "symbol:textformat.size",
    run = function(p) zwei.largetype(p.text) end },
}
for _, group in ipairs { CASE, URL, BASE64, INSPECT } do
  for _, op in ipairs(group) do
    actions[#actions + 1] = { op[1], accepts = { "text" }, icon = "symbol:" .. op[2],
                              run = function(p) return transform(op, p.text) end }
  end
end

local function edit_input(op)
  local ui <const> = zwei.ui
  local draft = { text = "" }
  local function submit(paste)
    if transform(op, draft.text, paste) and not paste then zwei.hide() end
  end
  zwei.push {
    title = op[1], icon = "symbol:" .. op[2], size = { 520, 246 },
    ui = function()
      local buttons = { gap = 8, ui.spacer { grow = true } }
      if not op.show then
        buttons[#buttons + 1] = ui.button { "Paste Result", on = function() submit(true) end }
      end
      buttons[#buttons + 1] = ui.button { op.show and "Show Count" or "Copy Result", style = "primary",
                                          on = function() submit(false) end }
      return ui.col { pad = 16, gap = 10, align = "fill",
        ui.text { "Type or paste text", style = "label" },
        ui.editor { bind = { draft, "text" }, grow = true },
        ui.row(buttons),
      }
    end,
  }
end

local function operation(op, input)
  local function apply(paste) return transform(op, input or zwei.clip.get(), paste) end
  local icon = "symbol:" .. op[2]
  local result = {
    title = op[1], icon = icon, action = op.show and "Show Count" or "Copy Result",
    run = function() return apply(false) end,
    actions = not op.show and {
      { "Paste Result", key = "cmd+enter", run = function() return apply(true) end },
    } or nil,
  }
  if input ~= nil then return result end
  result.title, result.icon = "Use Clipboard", "symbol:doc.on.clipboard"
  local function edit() edit_input(op) end
  local function drill(item)
    zwei.push { title = item.title, icon = item.icon, items = {
      { title = "Type or Paste Text", icon = TEXT_ICON, run = edit },
      result,
    } }
  end
  return { title = op[1], icon = icon, subtitle = "Type, paste, or use the clipboard",
           action = "Enter Text", run = edit,
           drill = drill, drill_title = "Input Options" }
end

local function operations(group, input)
  local items = {}
  for _, op in ipairs(group) do items[#items + 1] = operation(op, input) end
  return items
end

local function show_operations(item, items)
  zwei.push { title = item.title, icon = item.icon, items = items, placeholder = "Search operations" }
end

local function group(title, icon, items)
  local function drill(item) show_operations(item, items) end
  return { title = title, icon = icon, run = drill, drill = drill, drill_title = "Show Operations" }
end

local uuid <const> = zwei.str.uuid

local LETTERS <const> = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ"
local DIGITS <const> = "23456789"
local CHARSET_NAMES <const> = { "Letters, Numbers & Symbols", "Letters & Numbers", "Letters Only" }
local CHARSETS <const> = { LETTERS .. DIGITS .. "-_.!@#", LETTERS .. DIGITS, LETTERS }
local MIN_LENGTH <const> = 8
local MAX_LENGTH <const> = 128
local PASSWORD_ICON <const> = "symbol:key"

local function password(n, charset)
  local set = CHARSETS[1]
  for i, name in ipairs(CHARSET_NAMES) do
    if name == charset then set = CHARSETS[i] break end
  end
  local random <close> = io.open("/dev/urandom", "rb")
  if not random then return nil end
  local size, out = #set, {}
  local ceiling = 256 - (256 % size)
  while #out < n do
    local bytes = random:read(256)
    if not bytes then return nil end
    for i = 1, #bytes do
      local b = bytes:byte(i)
      if b < ceiling then
        local k = b % size + 1
        out[#out + 1] = set:sub(k, k)
        if #out == n then break end
      end
    end
  end
  return table.concat(out)
end

local function copy_password(length, charset)
  local value = password(length, charset)
  if not value then
    zwei.toast("Could not generate a password", { kind = "error" })
    return false
  end
  if not zwei.clip.copy(value, { concealed = true, clear = zwei.opt.text.password_clear, toast = "password" }) then
    zwei.toast("Could not copy the password", { kind = "error" })
    return false
  end
  return true
end

local function password_options()
  local ui = zwei.ui
  local draft = { length = tostring(zwei.opt.text.password_length), charset = zwei.opt.text.password_charset }
  zwei.push {
    title = "Password Options", icon = PASSWORD_ICON, size = { 460, 158 },
    ui = function()
      local length = math.tointeger(draft.length)
      local valid = length and length >= MIN_LENGTH and length <= MAX_LENGTH
      return ui.col { pad = 18, gap = 12, align = "fill",
        ui.row { gap = 12, align = "center", ui.text { "Length" }, ui.spacer { grow = true },
                 ui.field { bind = { draft, "length" }, w = 76, placeholder = "8–128" } },
        ui.picker { "Allowed Characters", bind = { draft, "charset" }, choices = CHARSET_NAMES },
        ui.row { gap = 8, ui.spacer { grow = true },
                 ui.button { "Cancel", on = function() zwei.pop() end },
                 ui.button { "Generate & Copy", style = "primary", enabled = valid == true,
                             disabled = not valid and "Enter a whole number from 8 to 128" or nil,
                             on = function()
                               if valid and copy_password(length, draft.charset) then zwei.hide() end
                             end } },
      }
    end,
  }
end

local function show_base64(item)
  show_operations(item, operations(BASE64))
end

local function groups(item, input, generators)
  local encoding = operations(URL, input)
  table.insert(encoding, 1, group("Base64", BASE64_ICON, operations(BASE64, input)))
  local items = {
    group("Case & Cleanup", TEXT_ICON, operations(CASE, input)),
    group("Encoding", "symbol:percent", encoding),
    group("Inspect & Format", "symbol:curlybraces", operations(INSPECT, input)),
  }
  if generators then items[#items + 1] = generators end
  zwei.push { title = item.title, icon = item.icon, items = items, placeholder = "Search groups" }
end

local uuid_command <const> = { "Generate UUID", icon = "symbol:number", keywords = { "guid", "id" },
                               run = function() zwei.clip.copy(uuid()) end }
local password_command <const> = {
  "Generate Password", icon = PASSWORD_ICON, keywords = { "random", "secret" }, action = "Copy Password",
  run = function()
    if not copy_password(zwei.opt.text.password_length, zwei.opt.text.password_charset) then return false end
  end,
  drill = password_options, drill_title = "Password Options",
}

local function show_text(item)
  local generators = {
    { title = uuid_command[1], icon = uuid_command.icon, run = uuid_command.run },
    { title = password_command[1], icon = password_command.icon, run = password_command.run,
      action = password_command.action, drill = password_command.drill, drill_title = password_command.drill_title },
  }
  groups(item, nil, group("Generators", PASSWORD_ICON, generators))
end

local function clipboard_text()
  local text = zwei.clip.get()
  if text and text ~= "" then return text end
  zwei.toast("The clipboard has no text", { kind = "error" })
end

return {
  name = "text", title = "Text", icon = TEXT_ICON, order = 23,
  options = {
    { "password_length", 24, min = MIN_LENGTH, max = MAX_LENGTH, title = "Password Length", group = "Generators" },
    { "password_charset", CHARSET_NAMES[1], choices = CHARSET_NAMES, title = "Password Characters", group = "Generators" },
    { "password_clear", 30, type = "int", min = 0, max = 600, step = 5, unit = "s", title = "Clear Password After", group = "Generators" },
  },
  commands = {
    { "Text", icon = TEXT_ICON, keywords = { "transform", "case", "encode", "generate" },
      run = show_text, drill = show_text, drill_title = "Show Operations" },
    { "Base64", icon = BASE64_ICON, keywords = { "encode", "decode", "convert" },
      run = show_base64, drill = show_base64, drill_title = "Show Operations" },
    operation(BASE64[1]),
    operation(BASE64[2]),
    uuid_command,
    password_command,
    { "Large Type", icon = "symbol:textformat.size", keywords = { "show", "big" }, run = function()
      local t = zwei.ask("Text to show")
      if t then zwei.largetype(t) end
    end },
    { "Transform Clipboard", icon = TRANSFORM_ICON, keywords = { "text", "case", "encode" },
      run = function()
        local clip = clipboard_text()
        if not clip then return false end
        zwei.push { title = "Transform", placeholder = "Transform clipboard text",
                    items = zwei.drag.actions { text = clip } }
      end,
      drill = function(item)
        local clip = clipboard_text()
        if clip then groups(item, clip) end
      end, drill_title = "Browse Text Transforms" },
    { "Define Word", icon = "symbol:book", keywords = { "dictionary", "meaning" }, run = function()
      local w = zwei.ask("Word")
      if w then zwei.open("dict://" .. zwei.url.encode(w)) end
    end },
  },
  actions = actions,
}
