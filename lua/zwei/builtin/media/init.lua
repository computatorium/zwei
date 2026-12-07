local media, audio = zwei.media, zwei.audio
local nowplaying = require "zwei.builtin.media.nowplaying"
local show_nowplaying = not zwei.headless and require("zwei.pkg").feature_enabled("nowplaying")

local function step(d)
  return function()
    local v = audio.volume() or 0.5
    audio.volume(math.max(0, math.min(1, v + d * zwei.opt.media.step)))
    zwei.toast(string.format("Volume %d%%", math.floor((audio.volume() or 0) * 100 + 0.5)), { icon = "symbol:speaker.wave.2" })
  end
end

local function now_label()
  local n = media.now()
  if not n then return nil end
  return (n.playing and "Playing · " or "Paused · ") .. n.title .. " — " .. n.artist
end

local function devices()
  local out = {}
  for _, d in ipairs(audio.devices("output")) do
    out[#out + 1] = { title = d.name, icon = "symbol:" .. (d.current and "checkmark.circle.fill" or "hifispeaker"),
                      subtitle = d.current and "Current" or nil, run = function() audio.output(d) end }
  end
  return out
end

return {
  name = "media", title = "Media", icon = "symbol:music.note", order = 31,
  options = {
    { "player", "auto", choices = { "auto", "Music", "Spotify" }, title = "Player", group = "General" },
    { "step", 0.1, type = "number", min = 0.02, max = 0.25, step = 0.01, title = "Volume Step", group = "General" },
    table.unpack(nowplaying.options),
  },
  commands = {
    { "Play / Pause", icon = "symbol:playpause.fill", keywords = { "music", "song" },
      run = function() media.toggle() end },
    { "Now Playing", icon = "symbol:music.note", keywords = { "music", "song", "track" }, run = function()
      local label = now_label()
      zwei.toast(label or "Nothing is playing", { icon = "symbol:music.note" })
    end },
    { "Next Track", icon = "symbol:forward.fill", keywords = { "music", "skip" }, run = function() media.next() end },
    { "Previous Track", icon = "symbol:backward.fill", keywords = { "music" }, run = function() media.prev() end },
    { "Volume Up", icon = "symbol:speaker.plus", keep_open = true, run = step(1) },
    { "Volume Down", icon = "symbol:speaker.minus", keep_open = true, run = step(-1) },
    { "Toggle Mute", icon = "symbol:speaker.slash", run = function() audio.mute(not audio.mute()) end },
    { "Sound Output", icon = "symbol:hifispeaker.2", keywords = { "audio", "device", "headphones" },
      run = function()
        zwei.push { title = "Output", placeholder = "Output device", items = devices,
                    empty = { icon = "speaker.slash", title = "No Output Devices" } }
      end },
  },
  bar = show_nowplaying and nowplaying.bar or nil,
  events = show_nowplaying and nowplaying.events or nil,
  setup = show_nowplaying and nowplaying.setup or nil,
}
