local u = require("zwei.kit").util

local ID <const> = "com.apple.freeform"

return {
  name = "freeform", title = "Freeform", app = ID, summary = "Open Freeform boards",
  actions = {
    { "open", "Open Freeform", run = function() u.open(ID) end },
    { "board", "New Board", needs = "perm:accessibility",
      run = function()
        local a = zwei.app.open(ID) or zwei.app.find(ID)
        zwei.wait(0.8)
        a = zwei.app.find(ID) or a
        if not a then error("Freeform didn't open", 0) end
        a:focus()
        a:click { "File", "New Board" }
      end },
  },
}
