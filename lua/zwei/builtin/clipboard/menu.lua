local str, time = zwei.str, zwei.time

local function short(text) return str.truncate((text:sub(1, 400):gsub("%s+", " ")), 42) end

local function entry(e, i)
  return { short(e.text), key = i and i <= 9 and ("cmd+" .. i) or nil, detail = (e.app or "") .. " · " .. time.ago(e.at),
           icon = e.kind == "file" and ("file:" .. (e.file or "")) or nil,
           run = function()
             local files = zwei.clip._history_files(e)
             zwei.clip.set(files and { files = files } or e.text)
             zwei.toast("Copied")
           end }
end

return {
  options = {
    { "count", 12, key = "clipmenu.count", min = 3, max = 40, title = "Items in Menu" },
    { "clipmenu", false, key = "bar.clipmenu", title = "Clipboard Menu", type = "bool", group = "Items", order = 50 },
  },
  bar = {
    id = "clipmenu", name = "Clipboard Menu", order = 50, default = false, icon = "symbol:list.clipboard", tooltip = "Clipboard History",
    opts = { "clipmenu" },
    menu = function()
      local h = zwei.store("clipboard")
      local out = {}
      if #(h.pinned or {}) > 0 then
        out[#out + 1] = { header = "Pinned" }
        for _, e in ipairs(h.pinned) do out[#out + 1] = entry(e) end
      end
      out[#out + 1] = { header = "Recent" }
      local items = h.items or {}
      for i = 1, math.min(#items, zwei.opt.clipmenu.count) do out[#out + 1] = entry(items[i], i) end
      if #items == 0 then out[#out + 1] = { "No clipboard history", disabled = "History is empty" } end
      out[#out + 1] = "-"
      out[#out + 1] = { "Current Copied Content", icon = "symbol:doc.on.clipboard",
                        run = function() require("zwei.pkg").run("clipboard.current_copied_content") end }
      out[#out + 1] = { "Open Clipboard History", icon = "symbol:magnifyingglass", key = "cmd+f",
                        run = function() require("zwei.pkg").run("Clipboard History") end }
      out[#out + 1] = { "Clear History…", icon = "symbol:trash", run = function() require("zwei.pkg").run("Clear Clipboard History") end }
      return out
    end,
  },
}
