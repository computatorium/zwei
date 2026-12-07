local flow = require "zwei.flow"
local f = flow.new { name = "Daily Standup Note", icon = "list.bullet.clipboard", summary = "Every weekday at 9:00, writes a fresh standup note and opens it" }

local morning = f:at { "09:00", days = "weekdays" }
local note = f:text {
  [[
# Standup {date}

## Yesterday
- 

## Today
- 

## Blockers
- None
]],
}
local save = f:write { "~/Documents/Standup {date}.md" }
local open = f:open { "~/Documents/Standup {date}.md" }

f:wire(morning, note, save, open)

return f

--[[ zwei:layout
morning 80 140
note 360 140
save 640 140
open 920 140
]]
