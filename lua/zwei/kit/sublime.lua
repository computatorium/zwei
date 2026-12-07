local u = require("zwei.kit").util
local E = require("zwei.kit.editor")

local ID <const> = "com.sublimetext.4"

local function cli() return E.bundled(ID, "Contents/SharedSupport/bin/subl", "subl") end

local function subl(args)
  local c = cli()
  if c then
    table.insert(args, 1, c)
    return u.sh(args)
  end
  u.open(ID, args[#args])
end

local function recent()
  local raw = zwei.fs.read(zwei.path.expand("~/Library/Application Support/Sublime Text/Local/Session.sublime_session"))
  local data = raw and zwei.json.decode(raw) or {}
  local out, seen = {}, {}
  local function add(list, dir)
    for _, p in ipairs(list or {}) do
      if type(p) == "string" and not seen[p] then
        seen[p] = true
        out[#out + 1] = { path = p, dir = dir }
      end
    end
  end
  add(data.folder_history, true)
  local nws = (data.settings or {}).new_window_settings or {}
  add(nws.file_history, false)
  return out
end

return E.simple({ name = "sublime", title = "Sublime Text", id = ID, cli = "subl", url = "https://www.sublimetext.com" },
  function(path) subl { path } end,
  function(path, line) subl { path .. ":" .. line } end, recent)
