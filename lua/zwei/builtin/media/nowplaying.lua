local gfx, ui, media = zwei.gfx, zwei.ui, zwei.media
local T, art, panel = {}, {}, nil

local function playing() return T.title and T.title ~= "" end
local function line() return T.artist ~= "" and (T.title .. " — " .. T.artist) or T.title end

local function fetch()
  if not T.id then return end
  local key = zwei.str.join("|", T.id, T.title, T.artist, T.album)
  if art.key == key then return end
  if art.file then zwei.fs.rm(art.file) end
  art = { key = key }
  local file = zwei.paths.data .. "/nowplaying-" .. zwei.str.slug(key):sub(1, 80) .. ".img"
  if T.app == "Spotify" then
    local url = zwei.sh { "osascript", "-e", 'tell application "Spotify" to artwork url of current track' }
    if url and url:match("^https://") then zwei.sh { "curl", "-sL", "-m", "10", "--proto", "=https", "-o", file, (url:gsub("%s+$", "")) } end
  else
    zwei.sh { "osascript", "-e", ([[tell application "Music" to set d to raw data of artwork 1 of current track
set f to open for access POSIX file %s with write permission
set eof f to 0
write d to f
close access f]]):format(zwei.str.applescript(file)) }
  end
  if zwei.fs.exists(file) then art.file = file end
end

local function sync(t)
  if t then T = t else T = media.now() or {} end
  T.at = os.time()
  zwei.bar.update("nowplaying")
  local p <const> = panel
  if p then
    fetch()
    p:redraw()
  end
end

local function controls()
  return ui.row { gap = 8, align = "center",
    ui.button { "", icon = "symbol:backward.fill", style = "glass", on = media.prev },
    ui.button { "", icon = T.playing and "symbol:pause.fill" or "symbol:play.fill", style = "glass", on = media.toggle },
    ui.button { "", icon = "symbol:forward.fill", style = "glass", on = media.next } }
end

local Panel = { size = { 320, nil } }
function Panel:load()
  panel = self
  zwei.go(function() fetch() self:redraw() end)
  self.t = zwei.timer.every(1, function() self:redraw() end)
end
function Panel:close()
  self.t:stop()
  if panel == self then panel = nil end
end
function Panel:ui()
  if not playing() then return ui.col { pad = 18, ui.text { "Nothing playing", color = "dim" } } end
  local pos = (T.pos or 0) + (T.playing and os.time() - T.at or 0)
  local cover = art.file
  return ui.col { pad = 16, gap = 12, align = "fill",
    ui.row { gap = 14, align = "center",
      ui.canvas { w = 88, h = 88, draw = function(w, h)
        if cover then return gfx.image(cover, 0, 0, w, h, { r = 10 }) end
        gfx.color("text", 0.08)
        gfx.rect("fill", 0, 0, w, h, 10)
        gfx.color("dim")
        gfx.symbol("music.note", w / 2, h / 2, 34)
      end },
      ui.col { gap = 3, grow = true,
        ui.text { T.title, style = "headline", lines = 2 },
        ui.text { T.artist, color = "dim" },
        ui.text { T.album or "", color = "faint", lines = 1 } } },
    (T.len and T.pos) and ui.progress { math.min(1, pos / T.len) } or false,
    controls(),
  }
end

local function draw(w, h, it)
  local s = it.s
  if not s.text then return end
  gfx.color("text")
  gfx.symbol(s.playing and "music.note" or "pause.fill", 8, h / 2, 13)
  gfx.font(13)
  gfx.clip(18, 0, w - 18, h)
  local x, avail = 19, w - 19
  if s.tw <= avail then return gfx.text(s.text, x, h / 2, { valign = "middle" }) end
  if it.pass ~= s.rev then it.pass, it.t0 = s.rev, it.t end
  local e = it.t - it.t0 - 1.5
  local span = s.tw + 36
  local off = math.max(0, math.min(span, e * 28))
  gfx.text(s.text, x - off, h / 2, { valign = "middle" })
  gfx.text(s.text, x - off + span, h / 2, { valign = "middle" })
  return off < span
end

return {
  options = {
    { "width", 160, key = "nowplaying.width", min = 60, max = 400, title = "Maximum Width", unit = "pt" },
    { "marquee", true, key = "nowplaying.marquee", title = "Scroll Long Titles" },
    { "nowplaying", false, key = "bar.nowplaying", title = "Now Playing", type = "bool", group = "Items", order = 10 },
  },
  bar = {
    id = "nowplaying", name = "Now Playing", order = 10, default = false, draw = draw, panel = Panel,
    opts = { "nowplaying" },
    state = function()
      if not playing() then return { hidden = true } end
      local text = line()
      local tw = math.ceil(gfx.measure(text, nil, { 13 }))
      local o = zwei.opt.nowplaying
      local long = tw > o.width - 19
      return { text = text, tw = tw, playing = T.playing, w = math.min(o.width, tw + 21), tooltip = text,
               every = (T.playing and long and o.marquee) and 12 or nil, rev = os.time() // 12 }
    end,
    menu = function()
      if not playing() then return { { header = "Nothing Playing" } } end
      return {
        { header = T.app },
        { T.title, detail = T.artist, icon = "symbol:music.note", disabled = false },
        "-",
        { T.playing and "Pause" or "Play", icon = T.playing and "symbol:pause.fill" or "symbol:play.fill", run = media.toggle },
        { "Next Track", icon = "symbol:forward.fill", run = media.next },
        { "Previous Track", icon = "symbol:backward.fill", run = media.prev },
        "-",
        { "Open " .. T.app, run = function() zwei.app.open(T.id) end },
      }
    end,
  },
  events = { ["media.change"] = sync },
  setup = function()
    local function refresh(enabled)
      if enabled then zwei.go(sync) end
    end
    zwei.option.watch("bar.nowplaying", refresh)
    refresh(zwei.opt.bar.nowplaying)
  end,
}
