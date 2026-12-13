local u = require("zwei.kit").util

local ID <const> = "com.apple.TV"

local actions = u.player(ID, { { "show", "show of t" } }, { tracks = false })
table.insert(actions, 1, { "open", "Open TV", run = function() u.open(ID) end })

return { name = "tv", title = "TV", app = ID, summary = "Playback control for the TV app", actions = actions }
