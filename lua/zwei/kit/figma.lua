local u = require("zwei.kit").util

local ID <const> = "com.figma.Desktop"

local function recent()
  local raw = zwei.fs.read(zwei.path.expand("~/Library/Application Support/Figma/settings.json"))
  local data = raw and zwei.json.decode(raw) or {}
  local out, seen = {}, {}
  local function add(t, open)
    if t.path and t.title and not seen[t.path] then
      seen[t.path] = true
      out[#out + 1] = { title = t.title, url = "https://www.figma.com" .. t.path, kind = t.editorType, open = open,
                        time = (t.lastViewedAt or 0) / 1000 }
    end
  end
  for _, w in ipairs(data.windows or {}) do
    for _, t in ipairs(w.tabs or {}) do add(t, true) end
  end
  for _, t in ipairs(data.sharedTabHistory or {}) do add(t, false) end
  return out
end

return {
  name = "figma", title = "Figma", app = ID, url = "https://www.figma.com/downloads/", summary = "Open files and recent tabs",
  actions = {
    { "open", "Open Figma", run = function() u.open(ID) end },
    { "file", "Open File", params = { { "url", "url", hint = "figma.com link" } }, run = function(p) u.open(ID, p.url) end },
  },
  sources = {
    { "recent", "Recent Files", returns = "{title, url, kind, open}", ttl = 60, run = recent,
      item = function(f)
        return { title = f.title, subtitle = f.kind, badge = f.open and "open" or nil, url = f.url,
                 icon = "symbol:paintbrush.pointed", run = function() u.open(ID, f.url) end }
      end },
  },
}
