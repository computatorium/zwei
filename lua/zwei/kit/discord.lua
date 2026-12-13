local u = require("zwei.kit").util

local ID <const> = "com.hnc.Discord"

local function link(s)
  s = zwei.str.trim(s)
  local path = s:match("discord%.com/(channels/.+)$") or s:match("discordapp%.com/(channels/.+)$")
  if path then return "discord://-/" .. path end
  local code = s:match("discord%.gg/([%w-]+)") or s:match("discord%.com/invite/([%w-]+)")
  if code then return "discord://-/invite/" .. code end
  if s:find("^discord://") then return s end
  return nil
end

local function keys(chord)
  if not u.running(ID) then error("Discord isn't running", 0) end
  if not zwei.app.keys(ID, chord) then error("Couldn't bring Discord to the front", 0) end
end

return {
  name = "discord", title = "Discord", app = ID, url = "https://discord.com/download",
  summary = "Deep links to servers and channels, mute and deafen",
  actions = {
    { "open", "Open Discord", run = function() u.open(ID) end },
    { "go", "Open Link", params = { { "url", "string", "Link", hint = "discord.com/channels/… or invite" } },
      run = function(p) zwei.open(u.need(link(p.url), "not a Discord link: " .. p.url)) end },
    { "channel", "Open Channel", params = { { "server", "string", "Server ID" }, { "channel", "string", "Channel ID", opt = true } },
      run = function(p) zwei.open("discord://-/channels/" .. zwei.url.encode(p.server) .. (p.channel and ("/" .. zwei.url.encode(p.channel)) or "")) end },
    { "dms", "Direct Messages", run = function() zwei.open("discord://-/channels/@me") end },
    { "mute", "Toggle Mute", needs = "perm:accessibility", summary = "Sends ⌘⇧M to Discord",
      run = function() keys("cmd+shift+m") end },
    { "deafen", "Toggle Deafen", needs = "perm:accessibility", summary = "Sends ⌘⇧D to Discord",
      run = function() keys("cmd+shift+d") end },
  },
}
