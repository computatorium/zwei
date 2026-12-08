local K = require "zwei.kit"
local tm = K.textmate

local ICON <const> = "symbol:text.document"

local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then zwei.toast(tostring(err), { kind = "error", icon = ICON }) end
  end
end

local function projects() return K.items("textmate", "recent") end

return {
  name = "textmate", title = "TextMate", icon = ICON, order = 67, needs = "kit:textmate",
  commands = {
    { "TextMate: Recent Projects", icon = ICON, keywords = { "editor", "mate" },
      view = { title = "TextMate Projects", icon = ICON, placeholder = "Search projects", items = projects,
               empty = { icon = "folder", title = "No Recent Projects", subtitle = "Folders you open in TextMate appear here." } } },
    { "TextMate: Open Front Finder Folder", icon = ICON, needs = "kit:finder",
      run = guard(function() tm.open(K.finder.dir()) end) },
    { "TextMate: Open Finder Selection", icon = ICON, needs = "kit:finder", run = guard(function()
      local s = K.finder.selection()
      if #s == 0 then error("Nothing selected in Finder", 0) end
      for _, p in ipairs(s) do tm.open(p) end
    end) },
    { "TextMate: New Document from Clipboard", icon = ICON, keywords = { "paste" },
      run = guard(function() tm.new(zwei.clip.get() or "") end) },
    { "TextMate: Open File at Line…", icon = ICON, run = guard(function()
      local spec = zwei.ask("File and line", { placeholder = "~/src/main.lua:42", icon = ICON })
      if not spec or spec == "" then return end
      local path, line = spec:match("^(.-):(%d+)$")
      tm.file(path or spec, tonumber(line) or 1)
    end) },
  },
  actions = {
    { "Open in TextMate", accepts = { "text" }, icon = "bundle:com.macromates.TextMate", run = function(p)
      zwei.go(guard(function() tm.new(p.text) end))
    end },
  },
}
