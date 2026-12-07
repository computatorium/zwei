local flow = require "zwei.flow"
local f = flow.new { name = "Pomodoro Focus", icon = "timer", summary = "Turns a Focus on while a Pomodoro work session runs" }

local started = f:event { "pomodoro.start" }
local work = f:when { "input == \"work\"" }
local focus_on = f:dnd { true }
local finished = f:event { "pomodoro.done" }
local focus_off = f:dnd { false }

f:wire(started, work, focus_on)
f:wire(finished, focus_off)

return f

--[[ zwei:layout
started 80 80
work 360 80
focus_on 640 80
finished 80 240
focus_off 640 240
]]
