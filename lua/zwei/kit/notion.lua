local u = require("zwei.kit").util

local ID <const> = "notion.id"

return {
  name = "notion", title = "Notion", app = ID, url = "https://www.notion.com/desktop", summary = "Open pages in the app",
  actions = {
    { "open", "Open Notion", run = function() u.open(ID) end },
    { "page", "Open Page", params = { { "url", "url", hint = "notion.so link" } },
      run = function(p) zwei.open((p.url:gsub("^https?://", "notion://"))) end },
    { "search", "Search", run = function()
      u.open(ID)
      zwei.wait(0.6)
      zwei.key.tap("cmd+p")
    end, needs = "perm:accessibility" },
  },
}
