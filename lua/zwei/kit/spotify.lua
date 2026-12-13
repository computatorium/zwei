local u = require("zwei.kit").util

local T <const> = { check = true }
local ID <const> = "com.spotify.client"

local NOW <const> = [[
if player state is stopped then return ""
set US to character id 31
set t to current track
return (name of t) & US & (artist of t) & US & (album of t) & US & (duration of t) & US & player position & US & (player state as string) & US & (spotify url of t)]]

local PLAY <const> = [[
on run argv
  tell application id "com.spotify.client" to play track (item 1 of argv)
end run]]

local function num(s) return tonumber(((s or ""):gsub(",", "."))) end

return {
  name = "spotify", title = "Spotify", app = ID, url = "https://www.spotify.com/download/mac/", summary = "Playback, URIs and search",
  actions = {
    { "play", "Play", run = function() zwei.auto.tell(ID, "play", T) end },
    { "pause", "Pause", run = function() zwei.auto.tell(ID, "pause", T) end },
    { "toggle", "Play/Pause", run = function() zwei.auto.tell(ID, "playpause", T) end },
    { "next", "Next Track", run = function() zwei.auto.tell(ID, "next track", T) end },
    { "prev", "Previous Track", run = function() zwei.auto.tell(ID, "previous track", T) end },
    { "now", "Now Playing", returns = "{title, artist, album, len, pos, playing, uri} or nil",
      run = function()
        if not u.running(ID) then return nil end
        local out = zwei.auto.tell(ID, NOW, T)
        if out == "" then return nil end
        local f = zwei.str.split(out, "\31", true)
        return { title = f[1], artist = f[2], album = f[3], len = (num(f[4]) or 0) / 1000, pos = num(f[5]),
                 playing = f[6] == "playing", uri = f[7] }
      end },
    { "uri", "Play URI", params = { { "uri", "string", hint = "spotify:track:… or open.spotify.com link" } },
      run = function(p)
        local kind, id = p.uri:match("open%.spotify%.com/(%a+)/([%w]+)")
        u.osa(PLAY, kind and ("spotify:" .. kind .. ":" .. id) or p.uri)
      end },
    { "volume", "Set Volume", params = { { "level", "number", hint = "0–100" } },
      run = function(p) zwei.auto.tell(ID, "set sound volume to " .. math.floor(math.max(0, math.min(100, p.level))), T) end },
    { "shuffle", "Shuffle", params = { { "on", "bool", "Shuffle" } },
      run = function(p) zwei.auto.tell(ID, "set shuffling to " .. tostring(p.on), T) end },
    { "loop", "Repeat", params = { { "on", "bool", "Repeat" } }, run = function(p) zwei.auto.tell(ID, "set repeating to " .. tostring(p.on), T) end },
    { "search", "Search", params = { { "query", "string" } },
      run = function(p) zwei.open("spotify:search:" .. zwei.url.encode(p.query)) end },
  },
}
