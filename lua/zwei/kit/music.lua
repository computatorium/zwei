local u = require("zwei.kit").util

local T <const> = { check = true }
local ID <const> = "com.apple.Music"

local NOW <const> = [[
if player state is stopped then return ""
set t to current track
set US to character id 31
return (name of t) & US & (artist of t) & US & (album of t) & US & (duration of t) & US & player position & US & (player state as string)]]

local PLAYLIST <const> = [[
on run argv
  tell application id "com.apple.Music" to play playlist (item 1 of argv)
end run]]

local SEARCH <const> = [[
on run argv
  set US to character id 31
  set RS to character id 30
  set out to ""
  tell application id "com.apple.Music"
    set hits to search library playlist 1 for (item 1 of argv)
    set n to 0
    repeat with t in hits
      set n to n + 1
      if n > 60 then exit repeat
      set out to out & (name of t) & US & (artist of t) & US & (album of t) & US & (persistent ID of t) & RS
    end repeat
  end tell
  return out
end run]]

local TRACK <const> = [[
on run argv
  tell application id "com.apple.Music" to play (first track of library playlist 1 whose persistent ID is (item 1 of argv))
end run]]

local PLAYLISTS <const> = [[
var app = Application("com.apple.Music");
return app.userPlaylists().map(function (p) {
  return { name: p.name(), count: p.tracks.length, smart: p.smart() };
});]]

local function num(s) return tonumber(((s or ""):gsub(",", "."))) end

return {
  name = "music", title = "Music", app = ID, summary = "Playback, playlists and library search",
  actions = {
    { "play", "Play", run = function() zwei.auto.tell(ID, "play", T) end },
    { "pause", "Pause", run = function() zwei.auto.tell(ID, "pause", T) end },
    { "toggle", "Play/Pause", run = function() zwei.auto.tell(ID, "playpause", T) end },
    { "next", "Next Track", run = function() zwei.auto.tell(ID, "next track", T) end },
    { "prev", "Previous Track", run = function() zwei.auto.tell(ID, "previous track", T) end },
    { "now", "Now Playing", returns = "{title, artist, album, len, pos, playing} or nil",
      run = function()
        if not u.running(ID) then return nil end
        local out = zwei.auto.tell(ID, NOW, T)
        if out == "" then return nil end
        local f = zwei.str.split(out, "\31", true)
        return { title = f[1], artist = f[2], album = f[3], len = num(f[4]), pos = num(f[5]), playing = f[6] == "playing" }
      end },
    { "volume", "Set Volume", params = { { "level", "number", hint = "0–100" } },
      run = function(p) zwei.auto.tell(ID, "set sound volume to " .. math.floor(math.max(0, math.min(100, p.level))), T) end },
    { "shuffle", "Shuffle", params = { { "on", "bool", "Shuffle" } },
      run = function(p) zwei.auto.tell(ID, "set shuffle enabled to " .. tostring(p.on), T) end },
    { "loop", "Repeat", params = { { "mode", "enum", choices = { "off", "one", "all" } } },
      run = function(p) zwei.auto.tell(ID, "set song repeat to " .. p.mode, T) end },
    { "playlist", "Play Playlist", params = { { "name", "string" } }, run = function(p) u.osa(PLAYLIST, p.name) end },
    { "track", "Play Track", params = { { "id", "string", "Persistent ID" } }, run = function(p) u.osa(TRACK, p.id) end },
  },
  sources = {
    { "playlists", "Playlists", returns = "{name, count, smart}", ttl = 60,
      run = function()
        if not u.running(ID) then return {} end
        return u.jxa(PLAYLISTS) or {}
      end,
      item = function(pl)
        return { title = pl.name, subtitle = pl.count .. " tracks", icon = "symbol:music.note.list",
                 run = function() u.osa(PLAYLIST, pl.name) end }
      end },
    { "search", "Search Library", params = { { "query", "string" } }, returns = "{title, artist, album, id}",
      run = function(p)
        if not u.running(ID) then return {} end
        return u.rows(u.osa(SEARCH, p.query), { "title", "artist", "album", "id" })
      end,
      item = function(t)
        return { title = t.title, subtitle = zwei.str.join(" · ", t.artist, t.album), icon = "symbol:music.note",
                 run = function() u.osa(TRACK, t.id) end }
      end },
  },
}
