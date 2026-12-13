local str, time = zwei.str, zwei.time

local function history() return zwei.store("clipboard", { items = {}, pinned = {} }) end

local function short(text) return str.oneline(text, 42) end

-- The files of a history entry, or nil when it holds text.
local function files_of(e)
  if e.kind ~= "file" then return nil end
  if e.files and #e.files > 0 then return e.files end
  if e.file then return { e.file } end
end

local function entry(e, i)
  return { short(e.text), key = i and i <= 9 and ("cmd+" .. i) or nil, detail = (e.app or "") .. " · " .. time.ago(e.at),
           icon = e.kind == "file" and ("file:" .. (e.file or "")) or nil,
           run = function()
             local files = files_of(e)
             zwei.clip.copy(files and { files = files } or e.text, { toast = files and "files" or nil })
           end }
end

return {
  files_of = files_of,
  history = history,
  options = {
    { "count", 12, key = "clipmenu.count", min = 3, max = 40, title = "Items in Menu" },
    { "clipmenu", false, key = "bar.clipmenu", title = "Clipboard Menu", type = "bool", group = "Items", order = 50 },
  },
  bar = {
    id = "clipmenu", name = "Clipboard Menu", order = 50, default = false, icon = "symbol:list.clipboard", tooltip = "Clipboard History",
    opts = { "clipmenu" },
    menu = function()
      local h = history()
      local out = {}
      if #h.pinned > 0 then
        out[#out + 1] = { header = "Pinned" }
        for _, e in ipairs(h.pinned) do out[#out + 1] = entry(e) end
      end
      out[#out + 1] = { header = "Recent" }
      local items = h.items
      for i = 1, math.min(#items, zwei.opt.clipmenu.count) do out[#out + 1] = entry(items[i], i) end
      if #items == 0 then out[#out + 1] = { "No clipboard history", disabled = "History is empty" } end
      out[#out + 1] = "-"
      out[#out + 1] = { "Current Copied Content", icon = "symbol:doc.on.clipboard",
                        run = function() zwei.pkg.run("clipboard.current_copied_content") end }
      out[#out + 1] = { "Open Clipboard History", icon = "symbol:magnifyingglass", key = "cmd+f",
                        run = function() zwei.pkg.run("Clipboard History") end }
      out[#out + 1] = { "Clear History…", icon = "symbol:trash", run = function() zwei.pkg.run("Clear Clipboard History") end }
      return out
    end,
  },
}
