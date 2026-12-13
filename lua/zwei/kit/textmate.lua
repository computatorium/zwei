local u = require("zwei.kit").util
local E = require("zwei.kit.editor")
local B = require("zwei.kit.browser")

local ID <const> = "com.macromates.TextMate"

local function mate() return E.bundled(ID, "Contents/MacOS/mate", "mate") end

local function open(path, line)
  local m = mate()
  if m then
    local argv = { m, path }
    if line then argv = { m, "-l", tostring(line), path } end
    return u.sh(argv)
  end
  zwei.open(zwei.url.build("txmt://open", { url = "file://" .. path, line = line }))
end

local function recent()
  local out = {}
  local db = zwei.path.expand("~/Library/Application Support/TextMate/RecentProjects.db")
  for _, r in ipairs(B.sql(db, "SELECT key FROM kvdb")) do
    local st = zwei.fs.stat(r.key)
    if st then out[#out + 1] = { path = r.key, dir = st.dir, time = st.mtime } end
  end
  table.sort(out, function(a, b) return a.time > b.time end)
  return out
end

return E.simple({ name = "textmate", title = "TextMate", id = ID, cli = "mate", url = "https://macromates.com",
                  summary = "Open with mate, files at a line, recent projects" },
  function(path) open(path) end, function(path, line) open(path, line) end, recent, {
    { "new", "New Document", params = { { "text", "string", opt = true } },
      run = function(p)
        local m = mate()
        if not m then return u.open(ID) end
        u.sh({ m, "-" }, { stdin = p.text or "" })
      end },
  })
