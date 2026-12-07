local u = require("zwei.kit").util

local ID <const> = "com.apple.TV"

local function tell(body) return u.osa('tell application id "com.apple.TV"\n' .. body .. "\nend tell") end

local NOW <const> = [[
tell application id "com.apple.TV"
  if player state is stopped then return ""
  set US to character id 31
  set t to current track
  return (name of t) & US & (show of t) & US & (duration of t) & US & player position & US & (player state as string)
end tell]]

return {
  name = "tv", title = "TV", app = ID, summary = "Playback control for the TV app",
  actions = {
    { "open", "Open TV", run = function() u.open(ID) end },
    { "play", "Play", run = function() tell("play") end },
    { "pause", "Pause", run = function() tell("pause") end },
    { "toggle", "Play/Pause", run = function() tell("playpause") end },
    { "now", "Now Playing", returns = "{title, show, len, pos, playing} or nil",
      run = function()
        if not u.running(ID) then return nil end
        local out = u.osa(NOW)
        if out == "" then return nil end
        local f = zwei.str.split(out, "\31", true)
        return { title = f[1], show = f[2], len = tonumber((f[3]:gsub(",", "."))),
                 pos = tonumber((f[4]:gsub(",", "."))), playing = f[5] == "playing" }
      end },
    { "volume", "Set Volume", params = { { "level", "number", hint = "0–100" } },
      run = function(p) tell("set sound volume to " .. math.floor(math.max(0, math.min(100, p.level)))) end },
  },
}
