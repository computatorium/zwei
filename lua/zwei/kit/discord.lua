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
  local front = zwei.app.front()
  local a = zwei.app.find(ID)
  if not a or not a.running then error("Discord isn't running", 0) end
  a:focus()
  zwei.wait(0.3)
  zwei.key.tap(chord)
  zwei.wait(0.1)
  if front and front.id ~= ID then front:focus() end
end

return {
  name = "discord", title = "Discord", app = ID, url = "https://discord.com/download",
  summary = "Deep links to servers and channels, mute and deafen",
  actions = {
    { "open", "Open Discord", run = function() u.open(ID) end },
    { "go", "Open Link", params = { { "url", "string", "Link", hint = "discord.com/channels/… or invite" } },
      run = function(p) zwei.open(u.need(link(p.url), "not a Discord link: " .. p.url)) end },
    { "channel", "Open Channel", params = { { "server", "string", "Server ID" }, { "channel", "string", "Channel ID", opt = true } },
      run = function(p) zwei.open("discord://-/channels/" .. p.server .. (p.channel and ("/" .. p.channel) or "")) end },
    { "dms", "Direct Messages", run = function() zwei.open("discord://-/channels/@me") end },
    { "mute", "Toggle Mute", needs = "perm:accessibility", summary = "Sends ⌘⇧M to Discord",
      run = function() keys("cmd+shift+m") end },
    { "deafen", "Toggle Deafen", needs = "perm:accessibility", summary = "Sends ⌘⇧D to Discord",
      run = function() keys("cmd+shift+d") end },
  },
  link = link,
}
