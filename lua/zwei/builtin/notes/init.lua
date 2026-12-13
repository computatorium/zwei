local WORKER <const> = "zwei.builtin.notes.files"
local files <const> = require(WORKER)
local ui <const> = require "zwei.ui"
local fs <const> = zwei.fs
local path <const> = zwei.path
local str <const> = zwei.str
local ICON <const> = "symbol:note.text"
local SOURCE <const> = "notes.search"
local cache, pending, draft

local function pins()
  return zwei.store("notes", { pinned = {} }).pinned
end

local function cancel_scan()
  local scan = pending
  pending = nil
  if scan then scan.task:cancel() end
end

local function refresh()
  cache = nil
  cancel_scan()
  zwei.refresh(SOURCE)
end

local function set_pin(p, value)
  local state = zwei.store("notes", { pinned = {} })
  state.pinned[p] = value
  zwei.store.save(state)
end

local function notify(text)
  zwei.toast(text, { icon = ICON })
end

local function checked(p)
  if not files.stat(p) then zwei.fail("This note is no longer a regular file") end
  return p
end

local function open_folder()
  local dir = files.folder()
  local ok, err = fs.mkdir(dir)
  if not ok then zwei.fail(err) end
  zwei.open(dir)
end

local function compose(d)
  local baseline = d.initial or ""
  local status, conflict
  local function close()
    d.finished = true
    if draft == d then draft = nil end
    zwei.pop()
  end
  local function save(self, copy)
    local title = str.trim(d.title)
    if title == "" then title = files.title(d.body) end
    local result, err
    local newline = baseline:find("\r\n", 1, true) and "\r\n" or "\n"
    local sep = baseline == "" and "" or (baseline:sub(-1) == "\n" and newline or newline .. newline)
    local text = d.append and (baseline .. sep .. d.body) or d.body
    if copy or not d.path then
      if title == "" then status = "Enter a title or write a note."; self:redraw(); return end
      result, err = files.create(d.dir, title .. (copy and " (edited copy)" or ""), text)
    else
      if d.append and str.trim(d.body) == "" then
        status = "Enter text to append."; self:redraw(); return
      end
      result, err, conflict = files.save(d.path, baseline, text)
    end
    if not result then status = err; self:redraw(); return end
    close()
    refresh()
    notify(copy and "Saved edited copy" or d.append and "Appended to note" or "Saved note")
  end

  zwei.push {
    title = d.append and "Append to Quick Note" or d.path and "Edit Quick Note" or "New Quick Note",
    icon = ICON, size = { 620, 430 },
    ui = function(self)
      local header = d.path and ui.text { d.title, style = "headline", lines = 1 }
        or ui.field { bind = { d, "title" }, placeholder = "Title", size = "regular" }
      local save_label = d.append and "Append" or "Save"
      local buttons = { gap = 8, align = "center",
        ui.text { status or (d.append and "Text to append" or "Markdown"), color = "dim", lines = 2 },
        ui.spacer { grow = true }, ui.button { "Cancel", on = close } }
      if conflict then
        buttons[#buttons + 1] = ui.button { "Save a Copy", style = "primary", on = function() save(self, true) end }
      else
        buttons[#buttons + 1] = ui.button { save_label, style = "primary", on = function() save(self) end }
      end
      return ui.col { gap = 12, pad = 20, align = "fill", header,
        ui.card { grow = true, align = "fill", pad = 4, ui.editor { bind = { d, "body" }, grow = true } },
        ui.row(buttons),
      }
    end,
    close = function()
      if not d.finished and (d.body ~= (d.append and "" or baseline) or not d.path and d.title ~= ""
                             or not d.path and baseline ~= "") then
        draft = d
      end
    end,
  }
  if not zwei.visible() then zwei.show() end
end

local function new(text)
  text = text or ""
  local ok, err = files.validate(text)
  if not ok then zwei.fail(err) end
  compose { dir = files.folder(), title = files.title(text), initial = text, body = text }
end

local function edit(e, append)
  local text, err = files.full(e.path)
  if not text then zwei.fail(err) end
  compose { dir = path.dir(e.path), path = e.path, title = e.title, initial = text,
            body = append and "" or text, append = append }
end

local function capture(selection)
  local text
  if selection then
    zwei.hide()
    local selected = zwei.selection()
    text = selected and selected.text
    if selected and selected.files then text = table.concat(selected.files, "\n") end
  else
    text = zwei.clip.get()
  end
  if type(text) ~= "string" or str.trim(text) == "" then
    zwei.fail(selection and "Select text or files in the front app first" or "Copy text to the clipboard first")
  end
  new(text)
end

local function copy(e)
  local text, err = files.full(e.path)
  if not text then zwei.fail(err) end
  if not zwei.clip.copy(text, { toast = "note" }) then zwei.fail("Could not copy the note") end
end

local function rename(e)
  local title = zwei.ask("Rename Quick Note", { default = e.title, icon = ICON })
  if not title or str.trim(title) == "" then return end
  local p = files.target(path.dir(e.path), title, path.ext(e.path))
  if p == e.path then return end
  local ok, err, occupied = fs.move(checked(e.path), p, { exclusive = true })
  if not ok then zwei.fail(occupied and "A note with that name already exists" or err) end
  if pins()[e.path] then set_pin(e.path, nil); set_pin(p, true) end
  refresh()
  notify("Renamed note")
end

local function preview(e)
  local text, err, cropped = files.read(e.path, files.sample)
  if not text then return { text = err, title = e.title } end
  if cropped then text = text .. "\n\n*Preview truncated*" end
  return { markdown = text, title = e.title }
end

local function row(e, pinned)
  return {
    id = e.path, title = e.title, subtitle = os.date("%Y-%m-%d", e.mtime),
    icon = pinned and "symbol:pin.fill" or ICON, section = pinned and "Pinned" or "Notes",
    drag = { files = { e.path } }, action = "Edit", keep_open = true,
    run = function() edit(e) end,
    preview = function() return preview(e) end,
    actions = {
      { "Open in Default App", icon = "symbol:arrow.up.right.square", run = function() zwei.open(checked(e.path)) end },
      { "Open in Editor", icon = "symbol:chevron.left.forwardslash.chevron.right", run = function() zwei.edit(checked(e.path)) end },
      { "Append…", key = "cmd+shift+a", icon = "symbol:plus", keep_open = true, run = function() edit(e, true) end },
      { "Copy Note", key = "cmd+c", icon = "symbol:doc.on.doc", keep_open = true, run = function() copy(e) end },
      { "Copy Path", icon = "symbol:link", keep_open = true, run = function()
        zwei.clip.copy(checked(e.path), { toast = "note path" })
      end },
      { "Reveal in Finder", key = "cmd+r", icon = "symbol:folder", run = function()
        zwei.open(checked(e.path), { reveal = true })
      end },
      "-",
      { pinned and "Unpin" or "Pin", key = "cmd+p", icon = "symbol:pin", keep_open = true, run = function()
        checked(e.path)
        set_pin(e.path, not pins()[e.path] or nil)
        refresh()
      end },
      { "Rename…", key = "cmd+shift+r", icon = "symbol:pencil", keep_open = true, run = function() rename(e) end },
      { "Refresh Notes", icon = "symbol:arrow.clockwise", keep_open = true, run = refresh },
    },
  }
end

local function filtered(idx, text)
  if idx.err then
    return { { title = "Could Not Read Quick Notes", subtitle = idx.err, icon = "symbol:exclamationmark.circle",
               disabled = idx.err } }
  end
  local terms, only_pinned = {}, false
  for word in files.lower(text):gmatch("%S+") do
    if word == "is:pinned" then only_pinned = true else terms[#terms + 1] = word end
  end
  local pinned, out = pins(), {}
  local groups = { {}, {}, {}, {} }
  for _, e in ipairs(idx.notes) do
    local pin = pinned[e.path] == true
    if pin or not only_pinned then
      local matched, title_match = true, true
      for _, term in ipairs(terms) do
        if not e.match:find(term, 1, true) then
          title_match = false
          if not e.content or not e.content:find(term, 1, true) then matched = false; break end
        end
      end
      if matched then
        local group = groups[(pin and 0 or 2) + (title_match and 1 or 2)]
        if #group < 120 then group[#group + 1] = e end
      end
    end
  end
  for _, group in ipairs(groups) do
    for _, e in ipairs(group) do
      out[#out + 1] = row(e, pinned[e.path] == true)
      if #out == 120 then return out end
    end
  end
  return out
end

local function query(text, ctx)
  local dir = files.folder()
  local limit = zwei.opt.notes.content_limit
  local function same(e) return e and e.dir == dir and e.limit == limit end
  if same(cache) then
    local age = os.difftime(os.time(), cache.at)
    if age >= 0 and age < 12 then return filtered(cache, text) end
    if ctx then ctx.set(filtered(cache, text)) end
  end
  local scan = pending
  if not same(scan) then
    cancel_scan()
    scan = { dir = dir, limit = limit }
    pending = scan
    scan.task = zwei.go(function()
      local idx, err = zwei.worker(WORKER, { dir = dir, limit = limit })
      idx = idx or { err = err or "Could not scan the notes folder" }
      idx.dir, idx.limit, idx.at = dir, limit, os.time()
      if pending == scan then
        cache, pending = idx, nil
        return idx
      end
    end)
  end
  local idx = scan.task:join()
  return idx and filtered(idx, text) or {}
end

local function browse()
  zwei.push {
    title = "Quick Notes", icon = ICON, placeholder = "Search notes or type is:pinned", source = SOURCE,
    empty = { icon = "note.text", title = "No Matching Notes",
              action = { "New Quick Note…", run = function() new() end } },
  }
  if not zwei.visible() then zwei.show() end
end

return {
  name = "notes", title = "Quick Notes", icon = ICON, needs = "host",
  options = {
    { "directory", "", title = "Notes Folder", group = "Storage" },
    { "content_limit", 300, min = 0, max = 500, title = "Recent Notes to Search by Content", group = "Search" },
  },
  hotkeys = {
    { "search", "", title = "Search Quick Notes", run = browse },
    { "new", "", title = "New Quick Note", run = function() new() end },
    { "selection", "", title = "New Quick Note from Selection", run = function() capture(true) end },
    { "clipboard", "", title = "New Quick Note from Clipboard", run = function() capture(false) end },
  },
  sources = { { name = SOURCE, title = "Quick Notes", root = false, frecency = false, min_query = 0, query = query } },
  commands = {
    { "Search Quick Notes", id = "search", keywords = { "markdown", "scratchpad" }, keep_open = true, run = browse },
    { "New Quick Note…", id = "new", icon = "symbol:square.and.pencil", keep_open = true, run = function() new() end },
    { "New Quick Note from Selection", id = "selection", icon = "symbol:text.viewfinder", keep_open = true,
      run = function() capture(true) end },
    { "New Quick Note from Clipboard", id = "clipboard", icon = "symbol:doc.on.clipboard", keep_open = true,
      run = function() capture(false) end },
    { "Resume Quick Note Draft", id = "resume", icon = "symbol:clock.arrow.circlepath", keep_open = true, run = function()
      if not draft then zwei.fail("No unsaved Quick Note draft") end
      compose(draft)
    end },
    { "Open Quick Notes Folder", id = "folder", icon = "symbol:folder", run = open_folder },
  },
}
