local u = require("zwei.kit").util

local ID <const> = "com.apple.freeform"

return {
  name = "freeform", title = "Freeform", app = ID, summary = "Open Freeform boards",
  actions = {
    { "open", "Open Freeform", run = function() u.open(ID) end },
    { "board", "New Board", needs = "perm:accessibility",
      run = function()
        local a, err = zwei.app.open(ID, { wait = 2 })
        if not a then error(err or "Freeform didn't open", 0) end
        a:focus()
        a:click { "File", "New Board" }
      end },
  },
}
