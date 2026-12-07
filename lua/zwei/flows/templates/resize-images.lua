local flow = require "zwei.flow"
local f = flow.new { name = "Resize Selected Images", icon = "photo.stack", summary = "Scales the images selected in Finder to 1600 px" }

local trigger = f:command { "Resize Selected Images", icon = "photo.stack" }
local files = f:selection {}
local resize = f:shell { "sips -Z 1600 {input|sh}", each = true }
local done = f:toast { "Resized {count} images" }

f:wire(trigger, files, resize, done)

return f

--[[ zwei:layout
trigger 80 140
files 360 140
resize 640 140
done 920 140
]]
