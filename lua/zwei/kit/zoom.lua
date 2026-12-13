local u = require("zwei.kit").util

local ID <const> = "us.zoom.xos"

local function parse(s)
  s = zwei.str.trim(s)
  local host, id = s:match("https?://([%w.-]*zoom%.us)/[jsw]/(%d+)")
  if id then return host, id, s:match("[?&]pwd=([^&#]+)") end
  local digits = s:gsub("[%s-]", "")
  if digits:match("^%d+$") then return "zoom.us", digits end
  if s:find("^zoommtg://") then return nil, s end
end

return {
  name = "zoom", title = "Zoom", app = ID, url = "https://zoom.us/download", summary = "Join meetings by id or link",
  actions = {
    { "open", "Open Zoom", run = function() u.open(ID) end },
    { "join", "Join Meeting", params = { { "meeting", "string", hint = "meeting id or zoom.us link" },
                                         { "password", "string", opt = true } },
      run = function(p)
        local host, id, pwd = parse(p.meeting)
        if not id then error("not a Zoom meeting: " .. p.meeting, 0) end
        if not host then return zwei.open(id) end
        zwei.open(zwei.url.build("zoommtg://" .. host .. "/join", { action = "join", confno = id, pwd = p.password or pwd }))
      end },
  },
  parse = parse,
}
