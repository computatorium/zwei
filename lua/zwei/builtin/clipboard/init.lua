local str, time, clip = zwei.str, zwei.time, zwei.clip
local HISTORY <const> = "clipboard.history"
local menu = require "zwei.builtin.clipboard.menu"
local history <const> = menu.history

-- Launcher rows built from the history, kept between keystrokes until it changes (or a minute passes, for "ago").
local built, expiry
local ids = setmetatable({}, { __mode = "k" })
local next_id = 0

local function changed(name)
  built = nil
  zwei.refresh(name or HISTORY)
end

local function trim()
  local o = zwei.opt.clipboard
  local limit, keep, bytes = o.limit, o.keep or 0, (o.max_size or 16) * 1024 * 1024
  local h, out = history(), {}
  local now, next_at = os.time(), nil
  for _, e in ipairs(h.items) do
    local at = keep > 0 and e.at + keep or nil
    if #out < limit and (not at or at > now) and #e.text <= bytes then
      out[#out + 1], bytes = e, bytes - #e.text
      if at and (not next_at or at < next_at) then next_at = at end
    end
  end
  if #out ~= #h.items then
    h.items = out
    changed()
  end
  if expiry then expiry:stop() end
  expiry = next_at and zwei.timer.after(next_at - now, trim) or nil
end

local function key(e)
  local files = menu.files_of(e)
  return files and ("files:" .. table.concat(files, "\0")) or e.text, files ~= nil
end

local function id(e)
  if not ids[e] then
    next_id = next_id + 1
    ids[e] = tostring(next_id)
  end
  return ids[e]
end

local function same_files(a, b)
  if not a or not b or #a ~= #b then return false end
  for i, p in ipairs(a) do if p ~= b[i] then return false end end
  return true
end

local function forget(items, e)
  local files = menu.files_of(e)
  for i = #items, 1, -1 do
    local item = items[i]
    local previous = menu.files_of(item)
    if same_files(files, previous) or (not files and not previous and item.text == e.text) then
      table.remove(items, i)
    end
  end
end

local function remember(e)
  local o = zwei.opt.clipboard
  if not e or not e.text or e.text == "" or #e.text > o.max_length then return end
  local name, id = (e.app or ""):lower(), (e.app_id or ""):lower()
  for _, a in ipairs(o.ignore_apps) do
    if type(a) == "string" and a ~= "" and (name == a:lower() or id == a:lower()) then return end
  end
  if e.transient or (e.concealed and not o.concealed) or (e.kind == "file" and not o.files) then return end
  local h = history()
  local items = h.items
  forget(items, e)
  table.insert(items, 1, { text = e.text, at = os.time(), app = e.app, kind = e.kind or "text", file = e.file, files = e.files })
  zwei.store.save(h)
  trim()
  changed()
end

local function paste(text, plain, files)
  zwei.hide()
  if zwei.opt.clipboard.paste then
    plain = plain or zwei.opt.clipboard.plain
    clip.paste(plain and { text = text, plain = true } or (files and { files = files } or text))
  else
    clip.set(not plain and files and { files = files } or text)
  end
end

local function entry(e, pinned)
  local files = menu.files_of(e)
  local label = str.oneline(e.text, 120)
  if files and #files > 1 then label = str.plural(#files, "file") .. " · " .. label end
  return {
    title = label, subtitle = (e.app or "") .. " · " .. time.ago(e.at),
    icon = pinned and "symbol:pin.fill" or (files and "file:" .. files[1] or "symbol:doc.on.clipboard"),
    text = not files and e.text or nil, drag = files and { files = files } or nil,
    id = id(e), action = zwei.opt.clipboard.paste and "Paste" or "Copy",
    preview = { text = e.text, mono = e.text:find("\n") ~= nil },
    run = function() paste(e.text, false, files) end,
    actions = function() return {
      { "Copy", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() clip.copy(files and { files = files } or e.text, { toast = files and "files" or nil }) end },
      { "Paste as Plain Text", key = "cmd+shift+enter", icon = "symbol:textformat", run = function() paste(e.text, true) end },
      { pinned and "Unpin" or "Pin", key = "cmd+p", icon = "symbol:pin", keep_open = true, run = function()
        local h = history()
        local list = h.pinned
        if pinned then
          forget(list, e)
        else
          forget(list, e)
          table.insert(list, 1, e)
        end
        zwei.store.save(h)
        changed()
      end },
      { "Large Type", key = "cmd+l", icon = "symbol:textformat.size", run = function() zwei.largetype(e.text) end },
      "-",
      { "Delete", key = "ctrl+delete", icon = "symbol:trash", keep_open = true, run = function()
        local h = history()
        forget(h.items, e)
        forget(h.pinned, e)
        zwei.store.save(h)
        changed()
      end },
    } end,
  }
end

local function rows()
  local paste = zwei.opt.clipboard.paste
  if built and built.paste == paste and os.time() - built.at < 60 then return built end
  local h, shown, shown_files = history(), {}, {}
  local function section(entries, name, pinned)
    local out = {}
    for _, e in ipairs(entries) do
      local value, files = key(e)
      local seen = files and shown_files or shown
      if not seen[value] then
        seen[value] = true
        local it = entry(e, pinned)
        it.section = name
        out[#out + 1] = it
      end
    end
    return out
  end
  built = { paste = paste, at = os.time(), pinned = section(h.pinned, "Pinned", true), recent = section(h.items, "Recent", false) }
  return built
end

local function items(text)
  local r = rows()
  local pinned = text == "" and table.move(r.pinned, 1, #r.pinned, 1, {}) or str.rank(text, r.pinned)
  local recent = text == "" and r.recent or str.rank(text, r.recent)
  return table.move(recent, 1, #recent, #pinned + 1, pinned)
end

local function clear()
  if not zwei.confirm("Clear pinned and recent clipboard history?", { ok = "Clear", danger = true }) then return end
  local h = history()
  h.items, h.pinned = {}, {}
  trim()
  changed("clipboard")
  zwei.store.flush()
  local backup = zwei.path.join(zwei.paths.store, "clipboard.json.corrupt")
  if zwei.fs.exists(backup) then assert(zwei.fs.rm(backup)) end
  zwei.toast("Clipboard history cleared")
end

local function current()
  local files = clip.files()
  local text = files and #files > 0 and table.concat(files, "\n") or clip.get()
  if text and text ~= "" then zwei.largetype(text) else zwei.toast("No text or files on the clipboard") end
end

local function snippets()
  local out = {}
  for name, text in pairs(zwei.opt.clipboard.snippets) do
    local function expand()
      local now = os.time()
      return str.fmt(text, { date = time.stamp(now, "date"), time = time.stamp(now, "time"),
                             clip = text:find("{clip}", 1, true) and clip.get() or "" })
    end
    out[#out + 1] = {
      title = name, subtitle = str.oneline(text, 80), icon = "symbol:text.quote", action = "Paste",
      run = function() zwei.hide() clip.paste { text = expand(), plain = true } end,
      preview = { text = text },
      actions = {
        { "Copy Expanded Snippet", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() clip.copy(expand()) end },
        { "Copy Template", icon = "symbol:text.quote", run = function() clip.copy(text) end },
        { "Edit Snippets…", icon = "symbol:gearshape", run = function() zwei.settings.open("clipboard") end },
      },
    }
  end
  table.sort(out, function(a, b) return a.title < b.title end)
  return out
end

return {
  name = "clipboard", title = "Clipboard", icon = "symbol:doc.on.clipboard", order = 20,
  needs = { "host" },
  options = {
    { "limit", 200, min = 10, max = 5000, title = "History Size", group = "History" },
    { "keep", "7d", type = "duration", title = "Keep For", group = "History" },
    { "max_size", 16, type = "int", min = 2, max = 256, unit = "MiB", title = "Recent History Storage", group = "History" },
    { "ignore_apps", { "1Password", "Bitwarden", "Keychain Access", "Passwords" }, type = "list", provider = "apps",
      title = "Ignored Apps", group = "Capture" },
    { "files", true, title = "Keep Copied Files", group = "Capture" },
    { "concealed", false, title = "Keep Concealed Items", group = "Capture" },
    { "max_length", 200000, min = 100, max = 2000000, step = 1000, unit = "bytes", title = "Longest Item", group = "Capture" },
    { "paste", true, title = "Paste on Select", group = "Paste" },
    { "plain", false, title = "Always Paste as Plain Text", group = "Paste" },
    { "snippets", { ["Today"] = "{date}" }, type = "map", title = "Snippets", group = "Snippets" },
    table.unpack(menu.options),
  },
  hotkeys = { { "history", "", title = "Clipboard History", run = function()
    zwei.show()
    zwei.pkg.open("clipboard.clipboard_history")
  end } },
  sources = { { name = HISTORY, title = "Clipboard History", root = false, frecency = false, query = items } },
  commands = {
    { "Clipboard History", icon = "symbol:doc.on.clipboard", keywords = { "paste", "copy" },
      run = function()
        zwei.push { title = "Clipboard", placeholder = "Search clipboard", source = HISTORY,
                    empty = { icon = "doc.on.clipboard", title = "No Clipboard History",
                              subtitle = "Text, links and files you copy appear here." } }
      end },
    { "Snippets", icon = "symbol:text.quote", keywords = { "text", "expand" },
      run = function()
        zwei.push { title = "Snippets", placeholder = "Search snippets", items = snippets,
                    empty = { icon = "text.quote", title = "No Snippets", subtitle = "Save text you type often and paste it from here.",
                              action = { "Add Snippet…", run = function() zwei.settings.open("clipboard") end } } }
      end },
    { "Clear Clipboard History", icon = "symbol:trash", run = clear },
    { "Current Copied Content", icon = "symbol:doc.on.clipboard", run = current },
  },
  bar = not zwei.headless and require("zwei.pkg").feature_enabled("clipmenu") and menu.bar or nil,
  setup = function()
    trim()
    for _, key in ipairs { "limit", "keep", "max_size" } do
      zwei.option.watch("clipboard." .. key, trim)
    end
  end,
  events = { ["clip.change"] = remember, ["sys.wake"] = trim },
}
