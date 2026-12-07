local time, gfx, ui = zwei.time, zwei.gfx, zwei.ui
local saved = zwei.store("pomodoro")
local tick, hold
local panels, repaint = {}, nil
local M = {}

local PHASES <const> = { work = "Focus", short = "Short Break", long = "Long Break" }
local ORDER <const> = { "work", "short", "long" }
local TINT <const> = { work = "accent", short = "green", long = "teal" }
local LENGTHS <const> = { work = "25m", short = "5m", long = "15m" }
local MAX_LENGTH <const> = 1e9

local function opt() return zwei.opt.pomodoro end

local S = {
  phase = saved.phase or "work", round = saved.round or 0,
  ends = saved.ends, left = saved.left, running = saved.running or false,
  day = saved.day, done = saved.done or 0, over = saved.over or false,
}

local function today() return os.date("%Y-%m-%d") end
local function valid_length(secs) return type(secs) == "number" and secs >= 1 and secs <= MAX_LENGTH end
local function length(phase)
  local secs = time.parse(opt()[phase])
  return valid_length(secs) and secs or time.parse(LENGTHS[phase])
end
local function active() return S.running or S.left ~= nil end

local function remaining()
  if S.running and S.ends then return S.ends - os.time() end
  return S.left or length(S.phase)
end

local function frac()
  if not active() then return 0 end
  return math.max(0, math.min(1, 1 - remaining() / length(S.phase)))
end

local function persist()
  saved.phase, saved.round, saved.ends, saved.left, saved.running = S.phase, S.round, S.ends, S.left, S.running
  saved.day, saved.done, saved.over = S.day, S.done, S.over
end

local function fmt(secs, seconds)
  local sign = secs < 0 and "+" or ""
  secs = math.abs(secs)
  if seconds == false then return sign .. math.max(1, math.ceil(secs / 60)) .. "m" end
  return sign .. time.fmt(secs, "clock")
end

local function round()
  local c = opt().cadence
  return S.phase == "work" and S.round % c + 1 or math.max(0, S.round - 1) % c + 1
end

local function title()
  local o = opt().menu
  local l = remaining()
  return (o.format:gsub("{(%w+)}", {
    time = fmt(l, o.seconds), min = tostring(math.max(0, math.ceil(l / 60))), phase = PHASES[S.phase],
    round = tostring(round()), rounds = tostring(opt().cadence),
  }))
end

local function summary()
  if not active() then return "Ready to focus" end
  return PHASES[S.phase] .. " · " .. fmt(remaining()) .. (S.running and "" or " · Paused")
end

local function panel_clock()
  if S.running and next(panels) then
    if not repaint then repaint = zwei.timer.every(1, gfx.redraw) end
  elseif repaint then
    repaint:stop()
    repaint = nil
  end
end

local function render()
  local b = zwei.bar.get("pomodoro")
  if b then b:update() end
  zwei.refresh("pomodoro:commands")
  panel_clock()
  local panel = next(panels)
  if panel then panel:redraw() end
end

local function schedule()
  if tick then tick:stop() end
  tick = nil
  if S.running and S.ends and not S.over then
    tick = zwei.timer.after(math.max(0, S.ends - os.time()), function()
      tick = nil
      M.finish()
    end)
  end
end

local function awake(on)
  if hold then hold:release() end
  hold = on and zwei.power.hold("display", "Zwei Pomodoro") or nil
end

function M.start(phase)
  if phase then S.phase, S.left = phase, nil end
  local secs = S.left or length(S.phase)
  S.ends, S.left, S.running, S.over = os.time() + secs, nil, true, false
  awake(S.phase == "work" and opt().with.caffeine)
  if opt().with.media == "pause_breaks" and S.phase ~= "work" then zwei.media.pause() end
  zwei.emit("pomodoro.start", S.phase)
  persist()
  schedule()
  render()
end

function M.pause()
  if not S.running then return end
  if opt().strict and S.phase == "work" then return zwei.toast("Strict mode: no pausing during focus") end
  S.left, S.ends, S.running = remaining(), nil, false
  awake(false)
  persist()
  schedule()
  render()
end

function M.toggle()
  if S.running then M.pause() else M.start() end
end

local function select_phase(phase)
  if phase == S.phase then return end
  if S.running then return M.start(phase) end
  S.phase, S.ends, S.left, S.over = phase, nil, nil, false
  persist()
  render()
end

function M.reset()
  awake(false)
  S.running, S.ends, S.left, S.phase, S.round, S.over = false, nil, nil, "work", 0, false
  persist()
  schedule()
  render()
end

local function next_phase()
  if S.phase ~= "work" then return "work" end
  return ((S.round + 1) % opt().cadence == 0) and "long" or "short"
end

function M.skip()
  if opt().strict and S.phase == "work" and S.running then return zwei.toast("Strict mode: finish this focus first") end
  local nxt = next_phase()
  if S.phase == "work" then S.round = S.round + 1 end
  S.phase, S.left, S.running, S.ends, S.over = nxt, nil, false, nil, false
  awake(false)
  persist()
  schedule()
  render()
end

function M.extend(secs)
  secs = secs or time.parse(opt().extend) or 300
  if S.running then S.ends = S.ends + secs else S.left = math.max(60, remaining() + secs) end
  S.over = false
  persist()
  schedule()
  render()
end

function M.finish()
  if not S.running or S.over then return end
  S.over = true
  local o = opt()
  local was, nxt = S.phase, next_phase()
  if was == "work" then
    S.round = S.round + 1
    if S.day ~= today() then S.day, S.done = today(), 0 end
    S.done = S.done + 1
    if o.log then
      local log = zwei.store("pomodoro.log")
      log[#log + 1] = { at = os.time(), secs = length("work") }
      zwei.store.save(log)
    end
  end
  awake(false)
  local b = zwei.bar.get("pomodoro")
  if b then b:animate(2.4) end
  zwei.emit("pomodoro.done", was)
  if o.notify then
    zwei.notify { title = was == "work" and "Focus complete" or "Break over",
                  body = "Next: " .. PHASES[nxt] .. " · " .. time.fmt(length(nxt), "long") }
  end
  local snd = was == "work" and o.sound.focus_end or o.sound.break_end
  if snd ~= "" then zwei.audio.play(snd, { volume = o.sound.volume }) end
  local auto = (nxt == "work" and o.auto.focus) or (nxt ~= "work" and o.auto.breaks)
  if o.overtime == "count" and not auto then
    persist()
    return render()
  end
  S.phase, S.left, S.running, S.ends, S.over = nxt, nil, false, nil, false
  if auto then M.start() else persist() schedule() render() end
end

-- menu bar -----------------------------------------------------------------

local function glyph(s, cx, cy)
  if not s.active then
    gfx.poly("fill", cx - 1.6, cy - 3, cx + 3, cy, cx - 1.6, cy + 3)
  elseif not s.running then
    gfx.rect("fill", cx - 2.4, cy - 2.6, 1.7, 5.2, 0.7)
    gfx.rect("fill", cx + 0.7, cy - 2.6, 1.7, 5.2, 0.7)
  elseif s.phase ~= "work" then
    gfx.circle("fill", cx, cy, 1.6)
  end
end

local function draw(w, h, it)
  local s = it.s
  local cx, cy, r = w / 2, h / 2, 7
  local col = s.over and "orange" or ((s.color and s.active) and TINT[s.phase] or "text")
  local p = it.pulse
  if p then
    local k = math.sin(p * math.pi * 3) ^ 2 * (1 - p)
    gfx.color(col, 0.45 * k)
    gfx.circle("fill", cx, cy, r + 1.2 * k)
  end
  if s.style == "pie" then
    gfx.width(1.4)
    gfx.color(col, s.active and 1 or 0.9)
    gfx.circle("line", cx, cy, r)
    if s.frac > 0 then
      gfx.arc("fill", cx, cy, r - 2.2, -math.pi / 2, -math.pi / 2 + math.pi * 2 * math.min(s.frac, 0.9999))
    end
    if not s.running then glyph(s, cx, cy) end
  else
    gfx.ring(cx, cy, r, s.frac, { width = s.active and 2.2 or 1.5, color = col, track = { "text", s.active and 0.28 or 1 } })
    gfx.color(col)
    glyph(s, cx, cy)
  end
end

local function phase_items()
  local out = {}
  for _, p in ipairs(ORDER) do
    out[#out + 1] = { PHASES[p], checked = S.phase == p, detail = time.fmt(length(p), "long"), run = function() M.start(p) end }
  end
  return out
end

local function menu()
  local goal, done = opt().goal, S.day == today() and S.done or 0
  return {
    { header = summary() },
    { S.running and "Pause" or (S.left and "Resume" or "Start " .. PHASES[S.phase]),
      icon = S.running and "symbol:pause.fill" or "symbol:play.fill", run = M.toggle },
    { "Skip to " .. PHASES[next_phase()], icon = "symbol:forward.end.fill", run = M.skip },
    { "Add " .. time.fmt(time.parse(opt().extend) or 300, "long"), icon = "symbol:plus", run = function() M.extend() end },
    { "Reset", icon = "symbol:arrow.counterclockwise", run = M.reset, disabled = not active() and S.round == 0 },
    "-",
    { "Focus Length", slider = function() return length("work") / 60 end, min = 5, max = 90, step = 5,
      icon = "symbol:timer", on = function(v) zwei.option.set("pomodoro.work", math.floor(v) .. "m") end },
    "-",
    { "Phase", icon = "symbol:circle.dashed", items = phase_items },
    { "Today", icon = "symbol:checkmark.circle", detail = done .. " of " .. goal .. " sessions" },
    { "Start Breaks Automatically", toggle = "pomodoro.auto.breaks" },
    { "Start Focus Automatically", toggle = "pomodoro.auto.focus" },
    "-",
    { "Pomodoro Settings…", icon = "symbol:gearshape", run = function() zwei.settings.open("pomodoro") end },
  }
end

-- panel --------------------------------------------------------------------

local Panel = { title = "Pomodoro", icon = "symbol:timer", size = { 340, nil } }

function Panel:load() panels[self] = true panel_clock() end
function Panel:close() panels[self] = nil panel_clock() end
function Panel:keypressed(key, event)
  if key ~= "enter" then return false end
  if not event["repeat"] then M.toggle() end
  return true
end

local function minutes(phase)
  local key = "pomodoro." .. phase
  return ui.option(key, { bind = false, value = length(phase), on = function(secs)
    if not valid_length(secs) then
      local err = type(secs) == "number" and secs > MAX_LENGTH and "Duration is too long"
        or "Enter a duration of at least 1 second"
      return zwei.toast(err, { kind = "warn" })
    end
    zwei.option.set(key, math.floor(secs + 0.5))
  end })
end

local function dial(w, h)
  local l = remaining()
  local tint = l < 0 and "orange" or TINT[S.phase]
  local cx, cy, r = w / 2, h / 2, math.min(w, h) / 2 - 6
  gfx.ring(cx, cy, r, frac(), { width = 8, color = tint, track = { "text", 0.08 } })
  gfx.color("text")
  gfx.font(24, "semibold", "rounded")
  gfx.text(fmt(l), 0, cy - 2, { w = w, align = "center", valign = "middle" })
  gfx.color("dim")
  gfx.font(11, "medium")
  gfx.text(S.running and PHASES[S.phase]:upper() or (active() and "PAUSED" or "READY"), 0, cy + 19,
           { w = w, align = "center", valign = "middle" })
end

local function dots(w, h)
  local goal, done = opt().goal, S.day == today() and S.done or 0
  local gap = math.min(16, (w - 8) / goal)
  for i = 1, goal do
    local x = 5 + (i - 1) * gap
    if i <= done then
      gfx.color(TINT.work)
      gfx.circle("fill", x, h / 2, 4.5)
    else
      gfx.color("text", 0.14)
      gfx.circle("fill", x, h / 2, 4.5)
    end
  end
end

function Panel:ui()
  local done = S.day == today() and S.done or 0
  local ends = S.running and S.ends and os.date("%H:%M", math.floor(S.ends))
  local names = {}
  for i, p in ipairs(ORDER) do names[i] = PHASES[p] end
  return ui.col { pad = 18, gap = 14, align = "fill",
    ui.row { align = "center", gap = 18,
      ui.canvas { w = 116, h = 116, draw = dial },
      ui.col { gap = 4,
        ui.text { PHASES[S.phase], style = "title" },
        ui.text { "Round " .. round() .. " of " .. opt().cadence, color = "dim" },
        ui.text { ends and ("Ends at " .. ends) or (active() and "Paused" or time.fmt(length(S.phase), "long")), color = "dim" } } },
    ui.row { gap = 6, wrap = true,
      ui.button { S.running and "Pause" or (S.left and "Resume" or "Start"), style = "primary",
                  icon = S.running and "symbol:pause.fill" or "symbol:play.fill", on = M.toggle },
      ui.button { "", icon = "symbol:forward.end.fill", style = "glass", tip = "Skip", on = M.skip },
      ui.button { "", icon = "symbol:plus", style = "glass", tip = "Add time", on = function() M.extend() end },
      ui.button { "", icon = "symbol:arrow.counterclockwise", style = "glass", tip = "Reset", on = M.reset } },
    ui.segmented { choices = names, value = PHASES[S.phase], on = function(v)
      for _, p in ipairs(ORDER) do if PHASES[p] == v then return select_phase(p) end end
    end },
    ui.glass { pad = 12, gap = 8, align = "fill",
      ui.row { ui.text { "Today", style = "headline" }, ui.spacer { grow = true },
               ui.text { done .. " of " .. opt().goal .. " · " .. time.fmt(done * length("work"), "long"), color = "dim" } },
      ui.canvas { h = 14, draw = dots } },
    minutes("work"),
    minutes(S.phase == "long" and "long" or "short"),
    ui.option("pomodoro.auto.breaks"),
  }
end

M.spec = {
  name = "pomodoro", title = "Pomodoro", icon = "symbol:timer", order = 41,
  needs = { "host" },
  options = {
    { "work", LENGTHS.work, type = "duration", title = "Focus", group = "Durations" },
    { "short", LENGTHS.short, type = "duration", title = "Short Break", group = "Durations" },
    { "long", LENGTHS.long, type = "duration", title = "Long Break", group = "Durations" },
    { "cadence", 4, min = 1, max = 12, title = "Long Break Every", unit = "sessions", group = "Durations" },
    { "extend", "5m", type = "duration", title = "Extend By", group = "Durations" },
    { "goal", 8, min = 1, max = 24, title = "Daily Goal", unit = "sessions", group = "Durations" },
    { "auto.breaks", true, title = "Start Breaks Automatically", group = "Flow" },
    { "auto.focus", false, title = "Start Focus Automatically", group = "Flow" },
    { "overtime", "stop", choices = { "stop", "count" }, title = "When Time Runs Out", group = "Flow" },
    { "strict", false, title = "Strict Focus", group = "Flow" },
    { "notify", true, title = "Notifications", group = "Alerts" },
    { "sound.focus_end", "Glass", type = "sound", title = "Focus End Sound", group = "Alerts" },
    { "sound.break_end", "Ping", type = "sound", title = "Break End Sound", group = "Alerts" },
    { "sound.volume", 0.7, type = "number", min = 0, max = 1, step = 0.05, title = "Volume", group = "Alerts" },
    { "with.caffeine", false, title = "Keep Mac Awake During Focus", group = "Integrations" },
    { "with.media", "none", choices = { "none", "pause_breaks" }, title = "Music", group = "Integrations" },
    { "log", true, title = "Keep History", group = "Integrations" },
    { "menu.show", "always", choices = { "always", "active", "never" }, title = "Show in Menu Bar", group = "Menu Bar" },
    { "menu.style", "ring+time", choices = { "ring", "pie", "time", "ring+time", "pie+time" }, title = "Style", group = "Menu Bar" },
    { "menu.format", "{time}", title = "Title Format", group = "Menu Bar" },
    { "menu.seconds", true, title = "Show Seconds", group = "Menu Bar" },
    { "menu.tint", true, title = "Tint by Phase", group = "Menu Bar" },
    { "menu.click", "panel", choices = { "panel", "menu", "toggle" }, title = "Click", group = "Menu Bar" },
  },
  bar = {
    id = "pomodoro", order = 90, show = "pomodoro.menu.show", draw = draw, menu = menu, panel = Panel, fps = 30,
    state = function()
      local o = opt().menu
      local style = o.style
      local shape = style:match("^(%a+)")
      return {
        active = active(), running = S.running, phase = S.phase, over = remaining() < 0, color = o.tint,
        style = shape, w = shape ~= "time" and 20 or 0, frac = math.floor(frac() * 240 + 0.5) / 240,
        title = (style:find("time") and (active() or shape == "time")) and title() or nil,
        tooltip = summary(), every = S.running and 1 or nil,
      }
    end,
    click = function()
      local c = opt().menu.click
      if c == "toggle" then M.toggle() else return c end
    end,
    scroll = function(dy) M.extend(dy > 0 and 60 or -60) end,
  },
  hotkeys = {
    { "toggle", "", title = "Start or Pause", run = function() M.toggle() end },
    { "skip", "", title = "Skip Phase", run = function() M.skip() end },
  },
  commands = {
    { "Pomodoro", icon = "symbol:timer", keywords = { "pomo", "focus", "timer" }, state = summary,
      view = function() return Panel end },
    { "Start Focus", icon = "symbol:play.fill", keywords = { "pomo", "focus" },
      when = function() return not S.running end, run = function()
        if S.phase == "work" and S.left then M.start() else M.start("work") end
      end },
    { "Pause Pomodoro", icon = "symbol:pause.fill", keywords = { "pomo" }, when = function() return S.running end,
      run = M.pause },
    { "Start Break", icon = "symbol:cup.and.saucer", keywords = { "pomo", "break" }, run = function() M.start("short") end },
    { "Skip Pomodoro Phase", icon = "symbol:forward.end.fill", keywords = { "pomo" }, run = M.skip },
  },
  setup = function()
    zwei.option.watch("pomodoro", render)
    if S.day ~= today() then S.day, S.done = today(), 0 end
    if S.running and S.ends and S.ends <= os.time() and not S.over then
      zwei.go(M.finish)
    else
      schedule()
    end
    zwei.on("sys.wake", function()
      schedule()
      render()
    end)
  end,
  teardown = function()
    if tick then tick:stop() end
    awake(false)
  end,
}

package.loaded["zwei.builtin.pomodoro"] = M
return M.spec
