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
  local artist = (n.artist or "") ~= "" and (" — " .. n.artist) or ""
  return (n.playing and "Playing · " or "Paused · ") .. (n.title or "") .. artist
end

local function devices(kind)
  return function()
    local out = {}
    for _, d in ipairs(audio.devices(kind)) do
      local icon = d.current and "checkmark.circle.fill" or (kind == "input" and "mic" or "hifispeaker")
      out[#out + 1] = { title = d.name, icon = "symbol:" .. icon, subtitle = d.current and "Current" or nil, run = function()
                          if d.current then return end
                          if audio[kind](d) == false then
                            return zwei.toast("Can't switch to " .. d.name, { kind = "error" })
                          end
                          zwei.toast((kind == "input" and "Input: " or "Output: ") .. d.name,
                                     { icon = kind == "input" and "symbol:mic" or "symbol:hifispeaker" })
                        end }
    end
    return out
  end
end

local function chooser(kind)
  return function()
    local input = kind == "input"
    zwei.push { title = input and "Input" or "Output", placeholder = input and "Input device" or "Output device",
                items = devices(kind),
                empty = { icon = input and "mic.slash" or "speaker.slash", title = input and "No Input Devices" or "No Output Devices" } }
  end
end

local function mute()
  local on = not audio.mute()
  audio.mute(on)
  zwei.toast(on and "Sound muted" or "Sound on", { icon = on and "symbol:speaker.slash" or "symbol:speaker.wave.2" })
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
    { "Toggle Mute", icon = "symbol:speaker.slash", keywords = { "sound", "silence" }, run = mute },
    { "Sound Output", icon = "symbol:hifispeaker.2", keywords = { "audio", "device", "headphones", "speaker" },
      needs = "host", run = chooser("output") },
    { "Sound Input", icon = "symbol:mic", keywords = { "audio", "device", "microphone" }, needs = "host", run = chooser("input") },
  },
  bar = show_nowplaying and nowplaying.bar or nil,
  events = show_nowplaying and nowplaying.events or nil,
  setup = show_nowplaying and nowplaying.setup or nil,
}
