local str, time, clip = zwei.str, zwei.time, zwei.clip
local HISTORY <const> = "clipboard.history"
local store
local menu = require "zwei.builtin.clipboard.menu"

local function history()
  if not store then
    store = zwei.store("clipboard")
    if not store.items then store.items = {} end
    if not store.pinned then store.pinned = {} end
  end
  return store
end

local function trim()
  local limit, keep = zwei.opt.clipboard.limit, time.parse(zwei.opt.clipboard.keep) or 0
  local h, out = history(), {}
  for _, e in ipairs(h.items) do
    if #out < limit and (keep == 0 or os.time() - e.at < keep) then out[#out + 1] = e end
  end
  h.items = out
end

local function same_files(a, b)
  if not a or not b or #a ~= #b then return false end
  for i, p in ipairs(a) do if p ~= b[i] then return false end end
  return true
end

local function forget(items, e)
  local files = clip._history_files(e)
  for i = #items, 1, -1 do
    local item = items[i]
    local previous = clip._history_files(item)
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
  local items = history().items
  forget(items, e)
  table.insert(items, 1, { text = e.text, at = os.time(), app = e.app, kind = e.kind or "text", file = e.file, files = e.files })
  trim()
  zwei.refresh(HISTORY)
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

local function title(text)
  local cut = #text > 1024 and utf8.len(text) and utf8.offset(text, 1025)
  if cut then
    local head = text:sub(1, cut - 1):gsub("%s+", " ")
    if utf8.len(head) > 120 then return str.truncate(head, 120) end
  end
  return str.truncate((text:gsub("%s+", " ")), 120)
end

local function entry(e, pinned)
  local files = clip._history_files(e)
  local label = files and #files > 1 and (#files .. " files · " .. title(e.text)) or title(e.text)
  return {
    title = label, subtitle = (e.app or "") .. " · " .. time.ago(e.at),
    icon = pinned and "symbol:pin.fill" or (files and "file:" .. files[1] or "symbol:doc.on.clipboard"),
    text = not files and e.text or nil, drag = files and { files = files } or nil,
    id = files and ("files:" .. table.concat(files, "\0")) or ("text:" .. e.text:sub(1, 64)), action = zwei.opt.clipboard.paste and "Paste" or "Copy",
    preview = { text = e.text, mono = e.text:find("\n") ~= nil },
    run = function() paste(e.text, false, files) end,
    actions = function() return {
      { "Copy", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() clip.set(files and { files = files } or e.text) end },
      { "Paste as Plain Text", key = "cmd+shift+enter", icon = "symbol:textformat", run = function() paste(e.text, true) end },
      { pinned and "Unpin" or "Pin", key = "cmd+p", icon = "symbol:pin", keep_open = true, run = function()
        local h = history()
        local list = h.pinned
        if pinned then
          forget(list, e)
        else
          table.insert(list, 1, e)
        end
        zwei.store.save(h)
        zwei.refresh(HISTORY)
      end },
      { "Large Type", key = "cmd+l", icon = "symbol:textformat.size", run = function() zwei.largetype(e.text) end },
      "-",
      { "Delete", key = "ctrl+delete", icon = "symbol:trash", keep_open = true, run = function()
        local h = history()
        forget(h.items, e)
        forget(h.pinned, e)
        zwei.store.save(h)
        zwei.refresh(HISTORY)
      end },
    } end,
  }
end

local function items(text)
  local h = history()
  local function section(entries, name, pinned)
    local out = {}
    for _, e in ipairs(entries) do
      local it = entry(e, pinned)
      it.section = name
      out[#out + 1] = it
    end
    return text == "" and out or str.rank(text, out)
  end
  local pinned = section(h.pinned, "Pinned", true)
  local recent = section(h.items, "Recent", false)
  return table.move(recent, 1, #recent, #pinned + 1, pinned)
end

local function clear()
  if not zwei.confirm("Clear pinned and recent clipboard history?", { ok = "Clear", danger = true }) then return end
  local h = history()
  h.items, h.pinned = {}, {}
  zwei.refresh(HISTORY)
  local menu = zwei.bar.get("clipmenu")
  if menu then
    menu.map = nil
    menu:update()
  end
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
      return (text:gsub("{(%w+)}", {
        date = os.date("%Y-%m-%d"), time = os.date("%H:%M"), clip = zwei.clip.get() or "",
      }))
    end
    out[#out + 1] = { title = name, subtitle = str.truncate(text:gsub("%s+", " "), 80), icon = "symbol:text.quote",
                      run = function() paste(expand()) end, preview = { text = text } }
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
    { "ignore_apps", { "1Password", "Bitwarden", "Keychain Access", "Passwords" }, type = "list", provider = "apps",
      title = "Ignored Apps", group = "Capture" },
    { "files", true, title = "Keep Copied Files", group = "Capture" },
    { "concealed", false, title = "Keep Concealed Items", group = "Capture" },
    { "max_length", 200000, min = 100, max = 2000000, step = 1000, unit = "characters", title = "Longest Item", group = "Capture" },
    { "paste", true, title = "Paste on Select", group = "Paste" },
    { "plain", false, title = "Always Paste as Plain Text", group = "Paste" },
    { "snippets", { ["Today"] = "{date}" }, type = "map", title = "Snippets", group = "Snippets" },
    table.unpack(menu.options),
  },
  hotkeys = { { "history", "", title = "Clipboard History", run = function()
    zwei.show()
    require("zwei.pkg").open("clipboard.clipboard_history")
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
  events = { ["clip.change"] = remember },
}
