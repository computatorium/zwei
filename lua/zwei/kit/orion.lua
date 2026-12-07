local u = require("zwei.kit").util
local B = require("zwei.kit.browser")

local ID <const> = "com.kagi.kagimacOS"
local web = B.webkit(ID)

return {
  name = "orion", title = "Orion", app = ID, url = "https://kagi.com/orion/", summary = "Open URLs and switch tabs",
  actions = {
    { "open", "Open URL", params = { { "url", "url" } }, run = function(p) u.open(ID, p.url) end },
    { "focus", "Switch to Tab", params = { { "window", "number" }, { "index", "number" } },
      run = function(p) web.focus(p.window, p.index) end },
  },
  sources = {
    { "tabs", "Tabs", returns = "{title, url, window, index}", ttl = 3, run = web.tabs,
      item = function(t)
        local it = B.page(t)
        it.run = function() web.focus(t.window, t.index) end
        return it
      end },
  },
}
