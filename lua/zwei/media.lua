local N <const> = _zwei_native

local M = {}

local players <const> = {
  { id = "com.spotify.client", name = "Spotify" },
  { id = "com.apple.Music", name = "Music" },
}

local function running(p) return N.host("app.running.one", { id = p.id }) ~= nil end

local function tell(p, body)
  return zwei.sh({ "osascript", "-e", "tell application " .. zwei.str.applescript(p.name) .. " to " .. body }, { timeout = 4 })
end

function M.player()
  local want = zwei.opt.media and zwei.opt.media.player or "auto"
  for _, p in ipairs(players) do
    if (want == "auto" or want == p.name) and running(p) then return p end
  end
end

function M.now()
  local p = M.player()
  if not p then return nil end
  local sep = "\31"
  local q = zwei.str.applescript(sep)
  local out = tell(p, string.format(
    "(get name of current track) & %s & (get artist of current track) & %s & (get album of current track) & %s & (player state as string) & %s & (player position as string) & %s & ((duration of current track) as string)",
    q, q, q, q, q))
  if not out then return nil end
  local f = zwei.str.split(out, sep, true)
  local len = tonumber(f[6])
  if p.name == "Spotify" and len then len = len / 1000 end
  return { title = f[1], artist = f[2], album = f[3], playing = f[4] == "playing", pos = tonumber(f[5]), len = len,
           app = p.name, id = p.id }
end

local function key(name)
  local p = M.player()
  if p then
    local cmd = { toggle = "playpause", play = "play", pause = "pause", next = "next track", prev = "previous track" }
    tell(p, cmd[name])
  else
    N.host("media.key", { key = name })
  end
end

function M.toggle() key("toggle") end
function M.play() key("play") end
function M.pause() key("pause") end
function M.next() key("next") end
function M.prev() key("prev") end

return M
