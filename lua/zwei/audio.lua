local N <const> = _zwei_native

local M = {}

local function osa(s) return zwei.sh({ "osascript", "-e", s }, { timeout = 5 }) or "" end

function M.volume(v)
  if v ~= nil then osa("set volume output volume " .. math.floor(math.max(0, math.min(100, v * 100)) + 0.5)) end
  local out = tonumber(osa("output volume of (get volume settings)"))
  return out and out / 100
end

function M.mute(on)
  if on ~= nil then osa("set volume output muted " .. tostring(on)) end
  return osa("output muted of (get volume settings)") == "true"
end

function M.devices(kind) return N.host("audio.devices", { kind = kind or "output" }) or {} end
function M.output(dev) return N.host("audio.device", { kind = "output", id = dev and (dev.id or dev) }) end
function M.input(dev) return N.host("audio.device", { kind = "input", id = dev and (dev.id or dev) }) end

function M.play(name, o)
  return N.host("sound.play", { name = name, volume = o and o.volume })
end

function M.sounds()
  local out = {}
  for _, dir in ipairs { "/System/Library/Sounds", "~/Library/Sounds" } do
    for _, e in ipairs(zwei.fs.list(dir)) do out[#out + 1] = zwei.path.stem(e.name) end
  end
  table.sort(out)
  return out
end

function M.say(text, o)
  o = o or {}
  local argv = { "say" }
  if o.voice then argv[#argv + 1], argv[#argv + 2] = "-v", o.voice end
  if o.rate then argv[#argv + 1], argv[#argv + 2] = "-r", tostring(o.rate) end
  argv[#argv + 1], argv[#argv + 2] = "--", text
  return zwei.proc.spawn(argv)
end

return M
