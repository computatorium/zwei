local time <const> = zwei.time
local TIMER <const> = "symbol:timer"
local WATCH <const> = "symbol:stopwatch"
local MAX <const> = 3e9
local HINT <const> = "Seconds, 7m30s, or 7:30"
local INVALID <const> = "Enter a duration greater than zero"
local INACTIVE <const> = "Timer is no longer active"
local MINUTES <const> = { 1, 3, 5, 10, 15, 25, 30, 45, 60 }

local S = {}
local alarm
local views = {}
local saved = zwei.store("countdown")

local function validate(v, max)
  local secs, err = time.parse(v, { max = max })
  if not secs then return nil, err end
  if secs <= 0 then return nil, INVALID end
  return secs
end

local function running() return S.cd and S.cd:running() or S.running == true end

local function persist()
  saved.state = S.mode == "watch" and { mode = "watch", acc = S.acc, laps = S.laps, running = S.running, t0 = S.t0 } or nil
end

local function update()
  persist()
  zwei.refresh("countdown")
  for _, source in pairs(views) do zwei.refresh(source) end
end

local function left() return S.cd and math.max(0, S.cd:left()) or 0 end
local function elapsed() return S.acc + (S.running and math.max(0, zwei.timer.wall() - S.t0) or 0) end
local function timer_label() return time.fmt(math.ceil(left()), "clock") end
local function watch_label() return time.fmt(math.floor(elapsed()), "clock") end

local function replace(state)
  if S.cd then S.cd:stop() end
  if alarm then alarm:stop() end
  S, alarm = state, nil
  update()
end

local function finish(total)
  replace { mode = "done" }
  alarm = zwei.timer.after(30, function() replace {} end)
  zwei.notify { title = "Timer done", body = time.fmt(total, "clock") .. " timer finished" }
  if zwei.opt.countdown.sound ~= "" then zwei.audio.play(zwei.opt.countdown.sound) end
end

local function restore()
  local cd = time.countdown { on_done = finish, persist = "countdown" }
  local s = saved.state
  if cd then
    S = { mode = "timer", cd = cd }
    saved.state = nil
  elseif type(s) == "table" and s.mode == "watch" and type(s.acc) == "number"
      and (not s.running or type(s.t0) == "number") then
    S = { mode = "watch", acc = s.acc, running = s.running == true, t0 = s.t0, laps = type(s.laps) == "table" and s.laps or {} }
  else
    saved.state = nil
    return
  end
  update()
end

local function timer(secs)
  -- Stop the old countdown before the new one saves itself: both persist in the same store.
  if S.cd then S.cd:stop() end
  S.cd = nil
  replace { mode = "timer", cd = time.countdown { secs = secs, on_done = finish, persist = "countdown" } }
end

local function stopwatch()
  replace { mode = "watch", t0 = zwei.timer.wall(), acc = 0, running = true, laps = {} }
end

local function reset() replace {} end

local function pause()
  if S.mode == "timer" then
    if S.cd:running() then
      if left() <= 0 then return end
      S.cd:pause()
    else
      S.cd:resume()
    end
  else
    if S.running then S.acc = elapsed() else S.t0 = zwei.timer.wall() end
    S.running = not S.running
  end
  update()
end

local function extend(secs)
  S.cd:extend(secs)
  update()
end

local function list(title, icon, items, placeholder)
  zwei.push { title = title, icon = icon, items = items, placeholder = placeholder, limit = 20 }
end

local function group(title, icon, items, placeholder)
  local function open()
    list(title, icon, items(), placeholder)
  end
  return { title = title, icon = icon, items = items, run = open, drill = function(item) open() end }
end

local function live(view)
  local query = view.query
  view.query = function(text, ctx)
    views[view] = ctx.source
    return query(text)
  end
  view.close = function() views[view] = nil end
  zwei.push(view)
end

local function input(title, icon, apply, limit)
  live {
    title = title, icon = icon, placeholder = HINT,
    query = function(text)
      if zwei.str.trim(text) == "" then return {} end
      local max = limit()
      if not max then return { { title = INACTIVE, disabled = INACTIVE } } end
      local secs, err = validate(text, max)
      if not secs then return { { title = err, subtitle = HINT, disabled = err } } end
      local label = secs % 1 == 0 and time.fmt(secs, "clock") or string.format("%.9g sec", secs)
      return { { title = title, subtitle = label, icon = icon, run = function()
        local remaining = limit()
        if not remaining or secs > remaining then return false end
        return apply(secs)
      end } }
    end,
  }
  if not zwei.visible() then zwei.show() end
end

local function presets()
  local out = {}
  for _, m in ipairs(MINUTES) do
    out[#out + 1] = {
      title = time.fmt(m * 60, "long"), icon = TIMER,
      run = function() timer(m * 60) end,
    }
  end
  out[#out + 1] = { title = "Custom…", subtitle = HINT, icon = "symbol:pencil", run = function()
    input("Start Timer", TIMER, timer, function() return MAX end)
  end }
  return out
end

local function laps(state)
  local out = {}
  for i, lap in ipairs(state.laps) do
    out[i] = { title = "Lap " .. (#state.laps - i + 1), subtitle = lap, detail = lap, icon = "symbol:flag",
               action = "Copy Time", run = function() zwei.clip.copy(lap, { toast = "lap" }) return false end }
  end
  return out
end

local function status(mode)
  if S.mode ~= mode then return end
  local label = mode == "timer" and timer_label() or watch_label()
  if not running() then return label .. " · Paused" end
  return mode == "timer" and label .. " left" or label
end

local function controls(mode)
  local out = {}
  if S.mode ~= mode then return out end
  local state, active = S, running()
  local function control(title, icon, run, subtitle)
    out[#out + 1] = { title = title, icon = icon, subtitle = subtitle, run = function()
      if S == state then run() end
      return false
    end }
  end
  control(active and "Pause" or "Resume", active and "symbol:pause.fill" or "symbol:play.fill", function()
    if running() == active then pause() end
  end, status(mode))
  if mode == "timer" then
    local function limit()
      if S == state and left() > 0 then return MAX - S.cd.total end
    end
    control("Add 1 Minute", "symbol:plus", function()
      local max = limit()
      if max and max >= 60 then extend(60) end
    end)
    out[#out].disabled = S.cd.total > MAX - 60 and "Duration is too long" or nil
    control("Add Time…", "symbol:plus.circle", function()
      input("Add Time", "symbol:plus.circle", function(secs)
        extend(secs)
        zwei.pop()
      end, limit)
    end)
    control("Cancel", "symbol:xmark", reset)
  else
    control("Lap", "symbol:flag", function()
      table.insert(S.laps, 1, watch_label())
      update()
    end)
    control("Reset", "symbol:arrow.counterclockwise", reset)
    if #S.laps > 0 then
      local entry = group("Laps", "symbol:flag", function() return laps(state) end, "Find a lap")
      entry.badge = tostring(#S.laps)
      out[#out + 1] = entry
    end
  end
  return out
end

local function timer_choices()
  return group("Start Timer", TIMER, presets, "Find a preset")
end

local function watch_choice()
  return { title = "Start Stopwatch", icon = WATCH, run = stopwatch }
end

local function panel(mode)
  live {
    title = mode == "timer" and "Timer" or "Stopwatch",
    icon = mode == "timer" and TIMER or WATCH,
    placeholder = mode == "timer" and "Find a preset or control" or "Find a control",
    query = function(text)
      local out = controls(mode)
      if mode == "timer" then
        if #out == 0 then out = presets() else out[#out + 1] = timer_choices() end
      elseif #out == 0 then
        out[1] = watch_choice()
      end
      return text == "" and out or zwei.str.rank(text, out)
    end,
  }
end

local function menu()
  local out = controls(S.mode == "timer" and "timer" or "watch")
  if #out > 0 then
    table.insert(out, 1, { header = (S.mode == "timer" and "Timer · " or "Stopwatch · ") .. status(S.mode) })
    out[2].subtitle = nil
    out[#out + 1] = "-"
  end
  out[#out + 1] = timer_choices()
  out[#out + 1] = watch_choice()
  return out
end

return {
  name = "countdown", title = "Timer & Stopwatch", icon = TIMER, order = 66,
  needs = { "host" },
  options = {
    { "show", "always", choices = { "always", "active" }, title = "Show in Menu Bar" },
    { "sound", "Glass", type = "sound", title = "Sound" },
  },
  bar = {
    id = "countdown", order = 70, default = false, show = "countdown.show", menu = menu,
    state = function()
      local m = S.mode
      if m == "timer" then
        return { active = true, icon = running() and TIMER or "symbol:pause.circle", title = timer_label(),
                 every = running() and 1 or nil, tooltip = "Timer" }
      elseif m == "watch" then
        return { active = true, icon = WATCH, title = watch_label(), every = running() and 1 or nil,
                 tooltip = "Stopwatch" }
      elseif m == "done" then
        return { active = true, icon = "symbol:bell.fill", title = "Done", tooltip = "Timer finished" }
      end
      return { icon = TIMER, tooltip = "Timer & Stopwatch" }
    end,
  },
  commands = {
    { "Start Timer", icon = TIMER, keywords = { "countdown", "alarm" },
      state = function() return status("timer") end,
      drill_title = "Timer Controls", drill = function(item) panel("timer") end,
      run = function(_, args)
        local value
        if args then
          value = args.text
          if value == nil then value = args[1] end
        end
        if value ~= nil then
          local secs, err = validate(value, MAX)
          if not secs then zwei.fail(err) end
          timer(secs)
          return
        end
        timer_choices().run()
        if not zwei.visible() then zwei.show() end
      end },
    { "Start Stopwatch", icon = WATCH, run = stopwatch,
      state = function() return status("watch") end,
      drill_title = "Stopwatch Controls", drill = function(item) panel("watch") end },
    { "Cancel Timer", icon = "symbol:xmark", when = function() return S.mode ~= nil end, run = reset },
  },
  setup = restore,
  teardown = function() if alarm then alarm:stop() end end,
}
